# CloudTeam DevOps Project – Service Bus → Blob via KEDA ScaledJob on Karpenter Spot nodes

## Purpose

A message dropped on an **Azure Service Bus queue** is picked up by a short-lived **Kubernetes Job**
that writes the message body to **Azure Blob Storage** as `YYYY-MM-DD-HH-MM-SS.txt`.

* **KEDA** watches the queue and creates one Job per message (**scales from 0**).
* The Jobs run only on **`ng-spot`**, a **Karpenter** NodePool of **Spot VMs** that exists only while there is work.
* All infrastructure is **Terraform**; everything is orchestrated **one-click by Jenkins**
  (chosen instead of ArgoCD — see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for every design decision).
* **No secrets anywhere**: every identity uses Entra ID (Workload Identity / service principal), Service Bus SAS keys are disabled.

```
                 Jenkins (one click)
                        │
 ┌──────────────────────┼────────────────────────────────────────────────────┐
 │ 1 bootstrap tfstate  │ 2 terraform apply │ 3 build+push │ 4 helm │ 5 e2e │
 └──────────────────────┴───────────────────┴──────────────┴────────┴───────┘
                                                                     │ send "I want to be in CloudTeam :)"
                                                                     ▼
   Service Bus queue ──(queue length)──► KEDA ──creates Job──► Pod on Karpenter "ng-spot" Spot node
          ▲                                                       │  (Workload Identity, no keys)
          └──────────── receive + complete ◄──────────────────────┤
                                                                  ▼
                                               Blob container: 2026-12-07-10-15-42.txt
```

## Repository layout

| Path | What it is |
|---|---|
| `app/main.py` | The worker: receive 1 message → upload blob → complete message |
| `app/Dockerfile` | Container image (python slim, non-root) |
| `app/tests/` | Unit tests (run without Azure) |
| `Terraform/` | RG, ACR, Storage+container, Service Bus+queue, AKS (+NAP/Karpenter, OIDC, Workload Identity), managed identities, RBAC |
| `helm/ng-spot-nodepool/` | Karpenter `NodePool` "ng-spot" (Spot) + `AKSNodeClass` |
| `helm/message-worker/` | `ServiceAccount`, KEDA `TriggerAuthentication`, KEDA `ScaledJob` |
| `scripts/bootstrap-backend.sh` | Creates the tfstate RG/storage/container from `backend.hcl` if missing |
| `scripts/build-push.sh` | Builds and pushes the image to ACR |
| `scripts/deploy-cluster.sh` | NodePool → KEDA → ScaledJob |
| `scripts/e2e_test.py` | Sends the test message and verifies the blob |
| `local/` | Docker Compose with Service Bus emulator + Azurite for **local** testing |
| `Jenkinsfile` | The one-click pipeline |
| `docs/ARCHITECTURE.md` | How it works end to end and why each choice was made |
| `jenkins/` | Local Jenkins (Docker Compose + DinD), plugins, Configuration-as-Code, SP creation script |
| `docs/JENKINS_SETUP.md` | Step-by-step Jenkins + service principal setup |

---

## 1. Prerequisites

| Tool | Used for |
|---|---|
| Azure subscription + Service Principal with **Owner** (or Contributor + User Access Administrator) | Terraform creates role assignments |
| Azure CLI (`az`) | login, backend bootstrap, ACR, AKS credentials |
| Terraform ≥ the version in `providers.tf` | infrastructure |
| Docker | image build (or use `BUILD_MODE=acr`) |
| Helm 3, kubectl | in-cluster deployment |
| Python 3.10+ | tests, e2e |
| Jenkins with plugins: Pipeline, Git, Credentials Binding, **Azure Credentials** | orchestration |

Global names must be unique — change them in `Terraform/terraform.tfvars` and `Terraform/backend.hcl`
if `homeworkregtest`, `homeworkstoragetest`, `homeworkbus-test` or `ktfstate` are taken.

## 2. Local testing first (no Azure, no cost)

The worker supports connection strings so it can run against emulators:
**Azure Service Bus Emulator** (+ SQL Server it needs) and **Azurite** (Blob).
`docker compose run worker` plays the role of one KEDA Job.

```powershell
# Windows / PowerShell, from the repo root (Docker Desktop running)
powershell -ExecutionPolicy Bypass -File local\run-local-test.ps1
```
```bash
# Linux / macOS / WSL
bash local/run-local-test.sh
```
What it does: unit tests → start emulators → send `"I want to be in CloudTeam :)"` → run the worker
container once → assert a blob named `YYYY-MM-DD-HH-MM-SS.txt` exists with exactly that content.
Stop with `docker compose -f local/docker-compose.yml down`.

Unit tests only: `cd app && pip install -r requirements-dev.txt && python -m pytest -v`

## 3. One-click deploy with Jenkins

> Full local Jenkins setup (Docker Compose with all tools, service principal script, credentials, job,
> first-run checklist and troubleshooting): **[docs/JENKINS_SETUP.md](docs/JENKINS_SETUP.md)**.

1. **Create the Service Principal** (once):
   ```bash
   az ad sp create-for-rbac --name sp-cloudteam-jenkins --role Owner \
     --scopes /subscriptions/<SUBSCRIPTION_ID>
   ```
2. In Jenkins → *Manage Credentials* add kind **Azure Service Principal**, id **`azure-sp`**.
3. Create a **Pipeline** job → *Pipeline script from SCM* → this repo → `Jenkinsfile`.
4. **Build with Parameters**:

| Parameter | Default | Meaning |
|---|---|---|
| `ACTION` | deploy | `deploy` full flow / `test` only send + verify against the deployed env / `destroy` everything |
| `ENVIRONMENT` | test | lowercase, part of names and the state key |
| `TFSTATE_LOCATION` | swedencentral | region for the backend if it gets created |
| `AUTO_APPROVE` | false | skip manual approval after plan |
| `BUILD_MODE` | docker | `docker` build on agent, or `acr` = `az acr build` |
| `KEDA_VERSION` | (latest) | pin the KEDA chart version |
| `RUN_E2E_TEST` | true | send the message and verify the blob |
| `TEST_MESSAGE` | I want to be in CloudTeam :) | message to send |
| `MESSAGE_COUNT` | 1 | how many messages to send (1–50); >1 adds a unique suffix to each |

Stages: **Checkout → Azure login → Bootstrap tfstate backend → Terraform init/validate → plan → Approval →
apply → Build & push image → Karpenter NodePool + KEDA + ScaledJob → E2E send & verify**.

**Typical lifecycle:** `deploy` once → `test` as many times as you like (e.g. `MESSAGE_COUNT=5` to watch
5 Jobs run in parallel) → `destroy`. A `test` run skips the backend, plan, apply, build and helm stages:
it only logs in, reads `terraform output`, checks that the ScaledJob exists, sends the message(s) and
waits for the matching blob(s).

## 4. Manual steps (same as the pipeline, for running by hand)

```bash
az login && az account set --subscription <SUBSCRIPTION_ID>
export TF_VAR_subscription_id=<SUBSCRIPTION_ID>
```

### 4.1 Terraform backend + infrastructure
```bash
bash scripts/bootstrap-backend.sh Terraform/backend.hcl swedencentral   # idempotent
cd Terraform
terraform init -backend-config=backend.hcl -backend-config="key=cloudteam-test.tfstate"
terraform plan -out=tfplan
terraform apply tfplan
cd ..
```

### 4.2 Build and push the Docker image
```bash
ACR=$(terraform -chdir=Terraform output -raw acr_name)
LOGIN=$(terraform -chdir=Terraform output -raw acr_login_server)
az acr login --name $ACR
docker build -t $LOGIN/message-worker:v1 app
docker push $LOGIN/message-worker:v1
# or simply:  IMAGE_TAG=v1 bash scripts/build-push.sh
```

### 4.3 Karpenter, KEDA, ScaledJob
```bash
IMAGE_REPOSITORY=$LOGIN/message-worker IMAGE_TAG=v1 bash scripts/deploy-cluster.sh
```

**Karpenter** – AKS ships Karpenter as a managed feature called *Node Auto-Provisioning (NAP)*.
Terraform enables it (`node_provisioning_profile { mode = "Auto" }`), which installs and runs the
Karpenter controller for us. The script then waits for the Karpenter CRDs and installs
`helm/ng-spot-nodepool`, which creates:
* `NodePool ng-spot` – `karpenter.sh/capacity-type: spot`, small D/B SKUs, taint `workload=ng-spot:NoSchedule`,
  consolidates empty nodes after 1 minute (back to zero nodes).
* `AKSNodeClass ng-spot` – OS image (Azure Linux) and disk size.

**KEDA** – installed from the official chart with Workload Identity enabled for the operator:
```bash
helm upgrade --install keda kedacore/keda -n keda --create-namespace \
  --set podIdentity.azureWorkload.enabled=true \
  --set podIdentity.azureWorkload.clientId=<keda_identity_client_id> \
  --set podIdentity.azureWorkload.tenantId=<tenant_id>
```

**ScaledJob** – `helm/message-worker`: `azure-servicebus` trigger, `messageCount: 1`, `minReplicaCount: 0`,
`nodeSelector karpenter.sh/nodepool: ng-spot` + matching toleration.

Check:
```bash
kubectl get nodepools,aksnodeclasses
kubectl -n keda get pods
kubectl -n cloudteam get scaledjob,triggerauthentication
```

## 5. Test case

**Input:** message `"I want to be in CloudTeam :)"`  
**Expected:** a new blob `YYYY-MM-DD-HH-MM-SS.txt` (UTC) in the container whose content is exactly the message.

Automated:
```bash
pip install -r scripts/requirements.txt
python scripts/e2e_test.py \
  --namespace   $(terraform -chdir=Terraform output -raw servicebus_fqdn) \
  --queue       $(terraform -chdir=Terraform output -raw servicebus_queue_name) \
  --account-url $(terraform -chdir=Terraform output -raw primary_blob_endpoint) \
  --container   $(terraform -chdir=Terraform output -raw storage_container_name)
```

Several messages at once (each gets a suffix like ` #3/5 (run a1b2c3)` so every blob can be matched
to its message; the test passes only when all N blobs exist with the correct name format):
```bash
python scripts/e2e_test.py ... --count 5
```

Manual alternatives (for debugging / live demo):
* **Azure Portal → Service Bus namespace → queue → Service Bus Explorer → Send messages**
* `python scripts/e2e_test.py ... --send-only` from your own machine. Your user then needs the
  *Azure Service Bus Data Sender* role on the queue: SAS keys are disabled, so there is no connection string.
  Note that `az` CLI cannot send Service Bus messages; it only manages namespaces and queues.

Watch it happen:
```bash
kubectl get nodeclaims -w                 # Karpenter creates a Spot node
kubectl -n cloudteam get jobs,pods -w     # KEDA creates the Job
az storage blob list --account-name <account> -c <container> --auth-mode login -o table
```
First message after idle takes ~2–5 minutes (Spot VM provisioning + image pull); later ones are seconds while the node is warm.

## 6. Cleanup
Jenkins `ACTION=destroy`, or `terraform -chdir=Terraform destroy`. The tfstate backend RG is kept on purpose; delete with
`az group delete -n kate-tfstate`.

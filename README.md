# CloudTeam DevOps Project
### Azure Service Bus → KEDA ScaledJob on Karpenter Spot nodes → Blob Storage

A message sent to an **Azure Service Bus queue** is picked up by a short-lived **Kubernetes Job** in **AKS**.
The Job saves the message to **Azure Blob Storage** as a file named `YYYY-MM-DD-HH-MM-SS.txt`.

* **KEDA** watches the queue and starts one Job per message. While the queue is empty, nothing runs (**scale from 0**).
* The Jobs run only on **`ng-spot`**, a **Karpenter** node pool of cheap **Spot VMs** that exists only while there is work.
* All Azure resources are created with **Terraform**.
* One **Jenkins** pipeline does everything, from an empty subscription to a verified test message.
* **No secrets in the code or the cluster.** Every component authenticates with Microsoft Entra ID
  (Workload Identity / service principal), and Service Bus access keys are disabled.

```
                          Jenkins pipeline (one click)
 ┌───────────────┬─────────────────┬──────────────┬─────────────────────────┬──────────────┐
 │ 1. tfstate    │ 2. Terraform    │ 3. Docker    │ 4. Helm: Karpenter pool │ 5. Send test │
 │    storage    │    apply        │ build + push │    + KEDA + ScaledJob   │    message   │
 └───────────────┴─────────────────┴──────────────┴─────────────────────────┴──────┬───────┘
                                                                                   │ "I want to be in CloudTeam :)"
                                                                                   ▼
   Service Bus queue ──(queue length)──► KEDA ──creates Job──► Pod on a Karpenter "ng-spot" Spot node
          ▲                                                           │  (Workload Identity, no keys)
          └───────────── receive + complete ◄─────────────────────────┤
                                                                      ▼
                                                   Blob container: 2026-12-07-10-15-42.txt
```

### Why Jenkins and not ArgoCD?
I chose Jenkins because it's the tool I know and understand well. ArgoCD is on my list of things to learn, and I'd
like to, but this assignment had a schedule, so I decided to build on what I know rather than spend the time learning
a new tool. I also wanted a true **plug-and-play** experience: one job, a few parameters, and it takes an empty
subscription all the way to a verified message, then can test it again or destroy everything. I knew I could achieve
that with Jenkins.

---

## Contents

1. [Assignment requirements → where they are implemented](#1-assignment-requirements--where-they-are-implemented)
2. [Repository layout](#2-repository-layout)
3. [Prerequisites](#3-prerequisites)
4. [Step 1 – Test locally (optional, no Azure needed)](#4-step-1--test-locally-optional-no-azure-needed)
5. [Step 2 – Prepare the Azure subscription](#5-step-2--prepare-the-azure-subscription)
6. [Step 3 – Start Jenkins and create the pipeline](#6-step-3--start-jenkins-and-create-the-pipeline)
7. [Step 4 – Deploy](#7-step-4--deploy)
8. [Step 5 – Test case](#8-step-5--test-case)
9. [Step 6 – Clean up](#9-step-6--clean-up)
10. [Manual deployment without Jenkins](#10-manual-deployment-without-jenkins)
11. [How it works](#11-how-it-works)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. Assignment requirements → where they are implemented

| Requirement | Implementation |
|---|---|
| Python script: receive a message from Service Bus, save it to Blob as `YYYY-MM-DD-HH-MM-SS.txt` | [`app/main.py`](app/main.py) (+ unit tests in `app/tests/`) |
| Docker image, pushed to ACR | [`app/Dockerfile`](app/Dockerfile), [`scripts/build-push.sh`](scripts/build-push.sh) |
| Terraform: Storage Account + Blob container, AKS, Service Bus queue | [`Terraform/`](Terraform) (also ACR, managed identities and RBAC) |
| Install Karpenter + Spot node pool `ng-spot` | AKS Node Auto-Provisioning (managed Karpenter) enabled in Terraform, plus [`helm/ng-spot-nodepool`](helm/ng-spot-nodepool) |
| Install KEDA | official KEDA Helm chart, in [`scripts/deploy-cluster.sh`](scripts/deploy-cluster.sh) |
| ScaledJob on `ng-spot`, Service Bus scaler, scale from 0 | [`helm/message-worker`](helm/message-worker) |
| Script or ArgoCD to configure the cluster | **Jenkins** pipeline [`Jenkinsfile`](Jenkinsfile) running the scripts above |
| Test: send `"I want to be in CloudTeam :)"`, verify the blob | [`scripts/e2e_test.py`](scripts/e2e_test.py), the last pipeline stage ([section 8](#8-step-5--test-case)) |

## 2. Repository layout

```
├── app/                      Python worker
│   ├── main.py               receive 1 message → upload blob → complete message
│   ├── Dockerfile            python slim image, runs as non-root
│   └── tests/                unit tests (no Azure needed)
├── Terraform/                RG, ACR, Storage, Service Bus, AKS (+Karpenter/NAP), identities, RBAC
│   ├── backend.hcl           where the Terraform state is stored
│   └── terraform.tfvars      all settings: region, names, VM size, versions
├── helm/
│   ├── ng-spot-nodepool/     Karpenter NodePool "ng-spot" (Spot) + AKSNodeClass
│   └── message-worker/       ServiceAccount, KEDA TriggerAuthentication, KEDA ScaledJob
├── scripts/
│   ├── bootstrap-backend.sh  creates the Terraform state storage if it doesn't exist
│   ├── build-push.sh         builds the image and pushes it to ACR
│   ├── deploy-cluster.sh     Karpenter NodePool → KEDA → ScaledJob
│   └── e2e_test.py           sends the test message(s) and checks the blob(s)
├── jenkins/                  local Jenkins in Docker + service principal and VM-size helper scripts
├── local/                    Service Bus emulator + Azurite, for testing on your own machine
└── Jenkinsfile               the one-click pipeline
```

---

## 3. Prerequisites

**On your machine**

| Tool | Needed for |
|---|---|
| [Docker Desktop](https://www.docker.com/products/docker-desktop/) | runs Jenkins and the local test |
| [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`az`) | creating the service principal, checks |
| [Git](https://git-scm.com/) | the repository (Git for Windows also gives you *Git Bash* for `.sh` scripts) |
| Python 3.10+ | only for running the tests outside Jenkins |

Terraform, Helm, kubectl and the other CLIs are **not** needed on your machine: they are built into the Jenkins image.

**In Azure**

* A subscription in which you have the **Owner** role (needed to create the service principal).
* **vCPU quota** in the chosen region: at least **4** for the AKS system node and **2** Spot
  (*Total Regional Low-priority vCPUs*) for the `ng-spot` node. [Step 2](#5-step-2--prepare-the-azure-subscription) shows how to check.

---

## 4. Step 1 – Test locally (optional, no Azure needed)

This runs the real worker image against two local stand-ins: Microsoft's **Service Bus emulator** and
**Azurite** for Blob Storage. Running the worker container once plays the role of one KEDA Job.

```powershell
# Windows PowerShell, from the repository root, with Docker Desktop running
powershell -ExecutionPolicy Bypass -File local\run-local-test.ps1
```
```bash
# Linux / macOS / WSL / Git Bash
bash local/run-local-test.sh
```

The script runs the unit tests, starts the emulators, sends `"I want to be in CloudTeam :)"`, runs the worker
once, and checks that a blob named `YYYY-MM-DD-HH-MM-SS.txt` exists with exactly that content.
It ends with `PASS: 1/1 message(s) stored as correctly named blobs`.

This proves the image, the Python logic and the file name format. It doesn't test Azure permissions, KEDA or
Karpenter; those only exist in Azure.

Stop the emulators afterwards: `docker compose -f local/docker-compose.yml down`

---

## 5. Step 2 – Prepare the Azure subscription

Run these once in PowerShell.

**2.1 Sign in**
```powershell
az login
az account set --subscription <SUBSCRIPTION_ID>
```

**2.2 A service principal for Jenkins**

Jenkins signs in to Azure as a **service principal**: an identity for an application rather than a person, with its
own secret and roles, so it can be revoked without touching anyone's personal account.

**Already have one?** Use it, and skip to 2.3. It needs:
* the **Owner** role on the subscription, or **Contributor + User Access Administrator**. Contributor alone isn't
  enough, because Terraform creates role assignments.
* a client secret. You'll need its **Client ID, Client Secret, Tenant ID and Subscription ID** in step 3.2.

On a subscription where these resources were never created, register the providers the project uses (once, safe to
repeat):
```powershell
foreach ($p in "Microsoft.ContainerService","Microsoft.ContainerRegistry","Microsoft.ServiceBus","Microsoft.Storage","Microsoft.ManagedIdentity","Microsoft.Compute","Microsoft.Network") { az provider register --namespace $p --wait }
```

**Don't have one?** This is how I created mine. The script does it all:
```powershell
powershell -ExecutionPolicy Bypass -File jenkins\create-sp.ps1 -SubscriptionId <SUBSCRIPTION_ID>
```
1. registers the resource providers above
2. shows your vCPU quota
3. creates `sp-cloudteam-jenkins` with the **Owner** role on the subscription
4. prints **Client ID, Client Secret, Tenant ID and Subscription ID**. The secret is shown **only once**:
   keep the window open until you've added it to Jenkins in step 3.2.

Either way, the pipeline needs no Microsoft Graph (directory) permissions.

**2.3 Check the region and VM size**

Some regions don't accept new subscriptions, and a VM size is only usable if the region offers it **and** your
subscription has quota for its family. This project uses **`swedencentral`** and **`Standard_D4as_v6`**.
To check, or to pick other values:
```powershell
powershell -ExecutionPolicy Bypass -File jenkins\check-vm-sizes.ps1 -Region swedencentral
az aks get-versions -l swedencentral -o table      # must list the kubernetes_version from terraform.tfvars
```
If you change the region or size, update `location` / `system_vm_size` / `kubernetes_version` in
`Terraform/terraform.tfvars`, and the `TFSTATE_LOCATION` parameter when you run the pipeline.

**2.4 Make the global names unique**

Storage account, ACR and Service Bus names must be unique across **all of Azure**, and `terraform plan` doesn't
check this. Check the current names (`true` = free):
```powershell
az storage account check-name --name ktfstate --query nameAvailable
az storage account check-name --name homeworkstoragetest --query nameAvailable
az acr check-name --name homeworkregtest --query nameAvailable
az servicebus namespace exists --name homeworkbus-test --query nameAvailable
```
If any of them prints `false`, add your initials to that name, then commit and push:

| File | Setting |
|---|---|
| `Terraform/backend.hcl` | `storage_account_name` (Terraform state) |
| `Terraform/terraform.tfvars` | `storage_account_name`, `acr_name`, `servicebus_namespace_name` |

---

## 6. Step 3 – Start Jenkins and create the pipeline

Jenkins runs on your own machine in Docker. It only makes outbound calls to Azure and GitHub, so nothing needs to
reach your machine from outside.

| File in `jenkins/` | What it does |
|---|---|
| `Dockerfile` | Jenkins LTS image with az, terraform, kubectl, helm, docker CLI and python3 built in |
| `plugins.txt` | Pipeline, Git, Credentials Binding, **Azure Credentials**, Timestamper, Stage View, Configuration as Code |
| `casc.yaml` | *Configuration as Code*: creates the admin user, so there is no setup wizard |
| `docker-compose.yml` | Jenkins + a Docker-in-Docker container that runs the image builds, so Jenkins never uses your machine's Docker engine. Port 8080 is only reachable from your own machine |

**3.1 Start Jenkins**
```powershell
cd jenkins
copy .env.example .env        # then edit .env and set a real admin password
docker compose up -d --build  # first build takes ~5-10 minutes
docker compose logs -f jenkins   # wait for "Jenkins is fully up and running", then Ctrl+C
```
Open **http://localhost:8080** (use `localhost`, not `127.0.0.1`) and log in with the user from `.env`.
Jobs, credentials and build history are kept in a Docker volume, so they survive restarts.
Stop with `docker compose stop`, start again with `docker compose start`.

**3.2 Add two credentials**: *Manage Jenkins → Credentials → System → Global credentials → Add Credentials*

| Kind | ID (exactly) | Values |
|---|---|---|
| **Azure Service Principal** | `azure-sp` | the 4 values of your service principal (step 2.2), then click **Verify Service Principal** |
| **Username with password** | `github` | your GitHub user + a token (see below). Not needed if the repo is public |

GitHub token: *GitHub → Settings → Developer settings → **Fine-grained tokens** → Generate*:
*Repository access* = only this repo, *Permissions* = **Contents: Read-only** (Metadata: Read-only is added
automatically). Jenkins only clones the repo, so it needs nothing more.

**3.3 Create the job**: *New Item → name `cloudteam-pipeline` → Pipeline → OK*, then under **Pipeline**:

| Field | Value |
|---|---|
| Definition | Pipeline script from SCM |
| SCM | Git |
| Repository URL | `https://github.com/<you>/<repo>.git` |
| Credentials | `github` (or *none* for a public repo) |
| Branch | `*/main` |
| Script Path | `Jenkinsfile` |

Click **Save**, then **Build Now** once. That first run only lets Jenkins read the pipeline parameters.
Afterwards the button becomes **Build with Parameters**.

---

## 7. Step 4 – Deploy

**Build with Parameters** → `ACTION = deploy`, leave the rest as default → **Build**.

| Parameter | Default | Meaning |
|---|---|---|
| `ACTION` | `deploy` | `deploy` = full flow · `test` = only send + verify on the existing environment · `destroy` = delete everything |
| `ENVIRONMENT` | `test` | lowercase; part of resource names and the state file name |
| `TFSTATE_LOCATION` | `swedencentral` | region for the Terraform state storage (only used when it's created) |
| `AUTO_APPROVE` | off | skip the manual approval after `terraform plan` |
| `BUILD_MODE` | `docker` | `docker` = build in Jenkins · `acr` = build in Azure with `az acr build` |
| `KEDA_VERSION` | latest | pin a KEDA Helm chart version |
| `RUN_E2E_TEST` | on | send the test message at the end of `deploy` |
| `TEST_MESSAGE` | `I want to be in CloudTeam :)` | the message to send |
| `MESSAGE_COUNT` | `1` | 1–50 messages; more than 1 adds a unique suffix to each |

What happens, stage by stage:

| # | Stage | What it does | Time |
|---|---|---|---|
| 1 | Azure login | signs in as the service principal | seconds |
| 2 | Bootstrap tfstate backend | creates the Terraform state storage from `backend.hcl` if it doesn't exist (with versioning and soft delete to protect the state). Terraform can't create its own backend, so this runs first | ~1 min first time |
| 3 | Terraform init & validate | connects to the state, checks the code | seconds |
| 4 | Terraform plan | shows what will be created; saved as the build artifact `tfplan.txt` | seconds |
| 5 | **Approval** | **the pipeline pauses for you**: open the build → **Paused for Input** (left menu) → **Apply** | you |
| 6 | Terraform apply | applies exactly the approved plan: 18 Azure resources | ~10-15 min (AKS) |
| 7 | Build & push image | builds `app/` and pushes it to ACR, tagged `<build number>-<git sha>` | 1-2 min |
| 8 | Karpenter + KEDA + ScaledJob | waits for Karpenter, creates `ng-spot`, installs KEDA, deploys the ScaledJob | 2-4 min |
| 9 | E2E test | sends the test message and waits for the blob ([section 8](#8-step-5--test-case)) | 3-5 min first time |

Two runs can't change the same state at once: Terraform locks the state file, and the job doesn't allow
concurrent builds.

The Python worker is **not** a Deployment, so no pod is running after stage 8. That's expected: the ScaledJob
is a template that KEDA uses to start a Job only when a message arrives.

---

## 8. Step 5 – Test case

**Input:** the message `I want to be in CloudTeam :)` sent to the Service Bus queue.
**Expected result:** a **new** blob in the container, named `YYYY-MM-DD-HH-MM-SS.txt` (UTC time),
containing exactly `I want to be in CloudTeam :)`.

### 8.1 Run it from Jenkins

* It runs automatically as the last stage of `deploy`.
* To run it again at any time: **Build with Parameters** → `ACTION = test`. That run skips Terraform, the build and
  Helm, and only sends and verifies.
* `MESSAGE_COUNT = 5` sends 5 messages at once, so you can watch KEDA run 5 Jobs in parallel.

A successful run ends like this in the console output:
```
>> sent 1 message(s) to 'homeworkqueue-test':
     'I want to be in CloudTeam :)'
   waiting for 1/1 blob(s)... (890s left)
   ok  2026-12-07-16-31-07.txt  <-  'I want to be in CloudTeam :)'
PASS: 1/1 message(s) stored as correctly named blobs
```

The first message after a quiet period takes **~3-5 minutes**: KEDA notices the message (≤10 s), Karpenter starts a
Spot VM (1-3 min), and the node pulls the image. Messages that follow while the node is still up take seconds.

### 8.2 See it for yourself

**In the Azure Portal:** Storage accounts → `homeworkstoragetest` → Containers → `homeworkcon-test` → open the newest
`.txt` file.

**From the command line** (Git Bash, or PowerShell with the same commands):
```bash
az aks get-credentials -g kates-homework -n k8s-test --admin   # once
kubectl get nodeclaims -w                       # Karpenter creates the Spot node
kubectl -n cloudteam get jobs,pods -w           # KEDA creates one Job per message
az storage blob list --account-name homeworkstoragetest -c homeworkcon-test --auth-mode login -o table
```
`az storage blob list` with `--auth-mode login` needs the *Storage Blob Data Reader* role for your own user.
Terraform gives that role only to the Jenkins service principal.

**Send a message by hand:** Azure Portal → Service Bus namespace → Queues → `homeworkqueue-test` →
**Service Bus Explorer** → **Send messages**. The `az` CLI can't send Service Bus messages.

---

## 9. Step 6 – Clean up

**Build with Parameters** → `ACTION = destroy` → approve on the **Paused for Input** page.
The plan should show `18 to destroy`. The test stage is skipped automatically.

Terraform deletes in dependency order (role assignments → cluster, registry, identities → resource group).
Everything inside the cluster (KEDA, the ScaledJob, Karpenter's Spot VMs) is removed together with AKS.
If a destroy stops halfway, run it again: it continues with what's left.

What stays, on purpose:

| Left over | Why | Remove when you're completely done |
|---|---|---|
| Resource group `kate-tfstate` | holds the Terraform state, so a later `deploy` works | `az group delete -n kate-tfstate --yes` |
| Service principal `sp-cloudteam-jenkins` | Jenkins' identity | `az ad sp delete --id <client-id>` |
| Jenkins on your machine | | `docker compose -f jenkins/docker-compose.yml down -v` |

Check that nothing billable is left: `az group list -o table` should show only `kate-tfstate`.

---

## 10. Manual deployment without Jenkins

The same steps the pipeline runs, for running by hand. Run them in **Bash** (Git Bash, WSL, Linux or macOS) with `az`,
`terraform`, `docker`, `helm` and `kubectl` installed.

```bash
az login
az account set --subscription <SUBSCRIPTION_ID>
export TF_VAR_subscription_id=<SUBSCRIPTION_ID>
```

### 10.1 Deploy the infrastructure with Terraform
```bash
# Terraform state storage (safe to re-run)
bash scripts/bootstrap-backend.sh Terraform/backend.hcl swedencentral

cd Terraform
terraform init -backend-config=backend.hcl -backend-config="key=cloudteam-test.tfstate"
terraform plan -out=tfplan        # review what will be created
terraform apply tfplan
cd ..
```

### 10.2 Build and push the Docker image to ACR
```bash
ACR=$(terraform -chdir=Terraform output -raw acr_name)
LOGIN=$(terraform -chdir=Terraform output -raw acr_login_server)

az acr login --name "$ACR"
docker build -t "$LOGIN/message-worker:v1" app
docker push "$LOGIN/message-worker:v1"
```
Or in one step: `IMAGE_TAG=v1 bash scripts/build-push.sh`.
Your user needs the **AcrPush** role on the registry. Terraform gives it to whoever runs `terraform apply`.

### 10.3 Install Karpenter's node pool, KEDA and the ScaledJob
```bash
IMAGE_REPOSITORY="$LOGIN/message-worker" IMAGE_TAG=v1 bash scripts/deploy-cluster.sh
```
The script reads every value it needs from `terraform output`. [Section 11](#11-how-it-works) explains what it installs.

### 10.4 Run the test case
```bash
pip install -r scripts/requirements.txt
python scripts/e2e_test.py \
  --namespace   "$(terraform -chdir=Terraform output -raw servicebus_fqdn)" \
  --queue       "$(terraform -chdir=Terraform output -raw servicebus_queue_name)" \
  --account-url "$(terraform -chdir=Terraform output -raw primary_blob_endpoint)" \
  --container   "$(terraform -chdir=Terraform output -raw storage_container_name)"
```
Add `--count 5` to send five messages. Terraform gives the *Service Bus Data Sender* and *Storage Blob Data Reader*
roles to whoever runs `terraform apply`, so the script works with that same login.

### 10.5 Delete everything
```bash
terraform -chdir=Terraform destroy
```

---

## 11. How it works

### 11.1 Life of one message
1. The message arrives in the queue.
2. **KEDA** checks the queue length every 10 seconds, sees 1 message, and creates **1 Job** from the ScaledJob template.
3. The Job's pod may only run on `ng-spot`. No such node exists yet, so the pod waits (*Pending*).
4. **Karpenter** sees the waiting pod and starts the cheapest Spot VM the `ng-spot` pool allows (1-3 minutes).
5. The pod starts. Azure Workload Identity gives it an Entra ID token for the managed identity `mi-message-worker`.
6. The worker **receives** the message (it's locked, not deleted yet), **uploads** it as `YYYY-MM-DD-HH-MM-SS.txt`,
   and only then **completes** it (deletes it from the queue).
7. The Job finishes. The queue is empty, so KEDA creates nothing more.
8. One minute after the node is empty, Karpenter deletes the Spot VM. Nothing is left running.

### 11.2 Karpenter: AKS Node Auto-Provisioning
On AKS, Karpenter is offered as a managed feature called **Node Auto-Provisioning (NAP)**. Terraform turns it on in
the cluster definition:
```hcl
node_provisioning_profile {
  mode               = "Auto"   # AKS installs and runs the Karpenter controller
  default_node_pools = "None"   # no default node pools: only the ones we create
}
```
NAP requires Azure CNI Overlay with the Cilium dataplane, which is why the cluster uses that network setup.

`scripts/deploy-cluster.sh` waits until the Karpenter resource types (CRDs) exist, then installs
[`helm/ng-spot-nodepool`](helm/ng-spot-nodepool):

| Object | Settings |
|---|---|
| `NodePool ng-spot` | `karpenter.sh/capacity-type: spot` · D-series, 2-vCPU VMs · `limits.cpu: 3` (matches the subscription's Spot quota, so Karpenter never asks for VMs Azure would reject) · taint `workload=ng-spot:NoSchedule` · empty nodes removed after 1 minute |
| `AKSNodeClass ng-spot` | node OS image (Azure Linux) and disk size |

The taint on the nodes plus the toleration and `nodeSelector` on the Jobs pin it both ways: the Jobs only run on
`ng-spot`, and nothing else runs there.

Check: `kubectl get nodepools,aksnodeclasses`

### 11.3 KEDA and the ScaledJob
KEDA is installed from the official chart, with Azure Workload Identity for the KEDA operator. That lets KEDA read
the queue length with its own managed identity (`mi-keda`) instead of a connection string:
```bash
helm repo add kedacore https://kedacore.github.io/charts
helm upgrade --install keda kedacore/keda -n keda --create-namespace \
  --set podIdentity.azureWorkload.enabled=true \
  --set podIdentity.azureWorkload.clientId=<keda_identity_client_id> \
  --set podIdentity.azureWorkload.tenantId=<tenant_id>
```

[`helm/message-worker`](helm/message-worker) contains:

| Object | Purpose |
|---|---|
| `ServiceAccount message-worker` | the worker pod's identity, linked to the managed identity `mi-message-worker` |
| `TriggerAuthentication` | tells KEDA to authenticate with its own Workload Identity |
| `ScaledJob message-worker` | the Job template: ACR image, settings, `nodeSelector karpenter.sh/nodepool: ng-spot` + toleration · trigger `azure-servicebus` · `messageCount: 1` · `minReplicaCount: 0` |

A **ScaledJob** (not a Deployment) fits this task: each message gets its own short run with a clear success or
failure, and nothing runs while the queue is empty.

Check: `kubectl -n keda get pods` and `kubectl -n cloudteam get scaledjob,triggerauthentication`
(the ScaledJob should show `READY True`)

### 11.4 Identities and permissions
| Identity | Used by | Roles |
|---|---|---|
| `mi-message-worker` (managed identity) | the worker pods | Service Bus **Data Receiver**, Storage Blob **Data Contributor** |
| `mi-keda` (managed identity) | the KEDA operator | Service Bus **Data Owner** (reading the queue length needs management rights) |
| AKS kubelet identity | pulling the image | **AcrPull** |
| Jenkins service principal | the pipeline | Owner on the subscription + AcrPush, Service Bus Data Sender, Storage Blob Data Reader |

The managed identities are linked to Kubernetes service accounts with **federated credentials** (Workload Identity).
No passwords, keys or connection strings are stored anywhere.

### 11.5 Design notes
* **Terraform only creates Azure resources.** Everything inside the cluster is installed with Helm after
  `terraform apply`. Configuring Terraform's Kubernetes/Helm providers from a cluster that the same run creates is a
  known source of plan errors.
* **No message is lost.** The worker completes a message only after the blob is written. If it fails, it releases
  the message for a retry; after 5 failed attempts the message goes to the dead-letter queue.
* **The worker never overwrites a file.** If two Jobs finish in the same second, the second one waits and uses the
  next second as its file name.
* **The AKS API is public** so a Jenkins outside the network can reach it. For production: a private cluster with a
  Jenkins agent inside the network, or `aks_api_authorized_ip_ranges` set to the Jenkins IP.
* **Limitations:** a message can, rarely, be saved twice: if the pod stops after the upload but before completing
  the message (at-least-once delivery). The first message after a quiet period takes a few minutes (cold Spot node).
  If no Spot capacity is available, Jobs wait.

---

## 12. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `RequestDisallowedByAzure ... region is currently not accepting new customers` | The region is closed to your subscription. Choose another region ([step 2.3](#5-step-2--prepare-the-azure-subscription)) |
| AKS creation fails on VM size or quota | The size isn't offered in the region, or its family has 0 quota. Run `jenkins\check-vm-sizes.ps1` and change `system_vm_size` |
| `StorageAccountAlreadyTaken` / registry name taken | A global name is in use. See [step 2.4](#5-step-2--prepare-the-azure-subscription) |
| `MissingSubscriptionRegistration` | A resource provider isn't registered. Run `create-sp.ps1` (it registers them) |
| `AuthorizationFailed ... roleAssignments/write` | The service principal isn't Owner. Re-run `create-sp.ps1` or add *User Access Administrator* |
| The **Apply** link in the console output does nothing | Approve from **Paused for Input** in the build's left menu instead |
| 403 right after `terraform apply` (ACR push, sending the message) | New role assignments take a few minutes to take effect. The scripts retry; if it still fails, run `ACTION=test` |
| E2E times out, pods stay `Pending` | Karpenter can't get a Spot VM (quota or capacity). Check `kubectl get nodeclaims` and `kubectl describe nodeclaim`. Ask for more Spot quota or change the family in `helm/ng-spot-nodepool/values.yaml` |
| `Cannot connect to the Docker daemon` in Jenkins | The `docker` sidecar container isn't running: `docker compose -f jenkins/docker-compose.yml ps` |

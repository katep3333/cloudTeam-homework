# Architecture & design decisions

How the solution works end to end, and why each technology and setting was chosen.
Setup instructions are in the [README](../README.md) and [JENKINS_SETUP.md](JENKINS_SETUP.md).

---

## 1. Overview

Jenkins runs one pipeline. It makes sure a place for Terraform state exists, runs Terraform to create
all Azure resources, builds the Python worker into a Docker image and pushes it to ACR, then uses helm
to deploy three things into AKS: a Karpenter Spot NodePool called `ng-spot`, KEDA, and a KEDA
`ScaledJob`. Last, it sends `"I want to be in CloudTeam :)"` to the Service Bus queue. KEDA sees
queue length 1 and creates a Job. The Job's pod can only run on `ng-spot`, and no such node exists yet,
so Karpenter creates a Spot VM. The pod starts, reads the message, writes it to Blob Storage as
`YYYY-MM-DD-HH-MM-SS.txt`, and marks the message complete. The queue is empty again, so KEDA creates no
more Jobs. Karpenter sees an empty node and deletes it. **Idle cost of the workload is zero.**

---

## 2. Where the worker is deployed – inside the ScaledJob

There is **no Deployment** for the worker, and right after a deploy **no pod is running**. That's by design.

* `scripts/deploy-cluster.sh` step 4/4 runs `helm upgrade --install message-worker helm/message-worker`
  with `image.repository`/`image.tag` set to the image Jenkins just pushed (passed via `image.env`).
* That release creates three objects in namespace `cloudteam`:
  * **ServiceAccount `message-worker`** – the pod's identity, mapped to `mi-message-worker` by Workload Identity
  * **TriggerAuthentication** – how KEDA itself authenticates to read the queue (`mi-keda`)
  * **ScaledJob `message-worker`** – contains a complete **Job template**: the ACR image, env vars, `ng-spot`
    nodeSelector and toleration, resources
* A Deployment keeps N pods running all the time. A ScaledJob is a **recipe registered with KEDA**:
  `minReplicaCount: 0` means nothing runs until there is work, and then KEDA creates one Kubernetes Job per message.
* So `kubectl -n cloudteam get scaledjob,jobs,pods` after deploy shows the ScaledJob `Ready=True` and no jobs or pods.
  Send a message, and a Job and pod appear (and a Spot node via Karpenter).

In short: the worker is an event-driven batch workload, not a service. Helm deploys a KEDA ScaledJob
holding the pod template with the ACR image. KEDA creates one Job per queue message, and Karpenter adds Spot
capacity only while those Jobs are pending. An empty queue costs nothing.

---

## 3. Life of one message (sequence)

| # | Who | What happens |
|---|---|---|
| 1 | Jenkins (`e2e_test.py`) | Sends the message using the Jenkins SP's Entra ID token (role *Service Bus Data Sender*) |
| 2 | KEDA operator | Every `pollingInterval` (10s) asks Service Bus for the queue's active message count, using **its own** identity `mi-keda` (role *Data Owner*, needed to read queue runtime properties) |
| 3 | KEDA | Count (1) ÷ `messageCount` (1) = 1 Job wanted, 0 running → creates **1 Job** |
| 4 | kube-scheduler | Pod requires `nodeSelector karpenter.sh/nodepool=ng-spot` and tolerates the `workload=ng-spot` taint. No matching node → pod is **Pending** |
| 5 | Karpenter (AKS NAP) | Sees the pending pod, picks the cheapest Spot SKU allowed by the NodePool, creates a **NodeClaim** → a Spot VM joins the cluster (~1–3 min) |
| 6 | Kubelet | Pulls the image from ACR using the kubelet identity (*AcrPull*, set in Terraform) |
| 7 | Workload Identity webhook | Because the pod has label `azure.workload.identity/use: "true"` and its ServiceAccount has the `client-id` annotation, it injects `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE` |
| 8 | Worker (`main.py`) | `DefaultAzureCredential` → `WorkloadIdentityCredential` exchanges the projected SA token for an Entra ID token for `mi-message-worker` (trust set by the **federated identity credential**) |
| 9 | Worker | `receive_messages(max_message_count=1)` → message is **locked** (peek-lock), not deleted yet |
| 10 | Worker | Uploads the body to Blob as `2026-12-07-10-15-42.txt`, `overwrite=False` |
| 11 | Worker | Only now does it call `complete_message` → the message is deleted. If the upload failed, it calls `abandon_message` so the message can be retried |
| 12 | Pod exits 0 | Job = Succeeded. KEDA keeps 5 successful Jobs in history; `ttlSecondsAfterFinished` cleans them up |
| 13 | Karpenter | Node is empty → after `consolidateAfter: 1m` the Spot VM is deleted |

---

## 4. Design decisions

### 4.1 Jenkins instead of ArgoCD
* The assignment allows "a script **or** ArgoCD". The goal here was **one flow from nothing to a verified result**:
  state backend → infra → image → cluster config → test. ArgoCD does only the in-cluster part. It can't create
  the cluster it runs in, build images, or send a test message.
* Jenkins gives a manual **approval gate** between `terraform plan` and `apply`, and **parameters** (env, destroy,
  auto-approve).
* Trade-off: ArgoCD is *pull-based GitOps*. It keeps fixing drift. Jenkins+helm is *push-based*: it
  applies once per run. In production, Jenkins/Terraform would build the platform and ArgoCD would own the in-cluster apps;
  the helm charts in `helm/` can be ArgoCD `Application`s without changes.

### 4.2 Karpenter = AKS Node Auto-Provisioning (NAP)
* On AWS you install Karpenter yourself with helm. On AKS, Microsoft ships Karpenter as a **managed** feature
  (NAP). `node_provisioning_profile { mode = "Auto" }` in Terraform installs and runs the Karpenter controller
  for you, so it is upgraded with the cluster.
* NAP needs **Azure CNI Overlay + Cilium dataplane**. That's why `network_profile` looks the way it does.
* `default_node_pools = "None"` → NAP creates no default NodePools. The only one is ours, `ng-spot`.
* "Install Karpenter" in our pipeline means: Terraform enables NAP, `deploy-cluster.sh` **waits for the Karpenter
  CRDs** (`nodepools.karpenter.sh`, `aksnodeclasses.karpenter.azure.com`), then installs the NodePool.
* Alternative: self-hosted `karpenter-provider-azure` via helm. It needs NAP off, extra identity and permissions
  setup, and you maintain it yourself. NAP is the supported path.

### 4.3 The `ng-spot` NodePool (`helm/ng-spot-nodepool`)
* `karpenter.sh/capacity-type In [spot]` → **only Spot VMs** (up to ~90% cheaper; can be evicted).
* Spot fits this workload: Jobs are short and idempotent. If a node is evicted, the message lock expires and
  another Job processes it.
* **Taint** `workload=ng-spot:NoSchedule` + the ScaledJob's **toleration** + **nodeSelector** = two-way pinning:
  the Jobs can only go to ng-spot, and nothing else goes there.
* `sku-family In [D]`, `sku-cpu < 3` → 2-vCPU general-purpose VMs. `limits.cpu: 3` keeps the pool inside the
  subscription's Spot quota (3 low-priority vCPUs), so at most one Spot node exists; with 0.1 CPU per Job, one
  node runs many Jobs in parallel. Sizing NodePool limits to the quota means Karpenter never tries VMs Azure would reject.
* `consolidationPolicy: WhenEmpty`, `consolidateAfter: 1m` → nodes are removed soon after the work is done.
* `AKSNodeClass` holds Azure-specific settings (image family, OS disk). Each NodePool must reference one.

### 4.4 KEDA ScaledJob (not ScaledObject)
* **ScaledObject** scales a long-running Deployment. **ScaledJob** creates a **Job per event**. The assignment asks
  for a ScaledJob, and it fits: each message gets its own run, the pod exits, and nothing runs while the queue is empty.
* `minReplicaCount: 0` → scale from zero. `messageCount: "1"` → one Job per message. `maxReplicaCount: 10` caps parallelism.
* `scalingStrategy: accurate` → KEDA subtracts Jobs that are already running from the queue length, so it doesn't
  over-create Jobs for messages that are already being handled.
* `TriggerAuthentication` with `podIdentity.provider: azure-workload` → the **KEDA operator** uses Workload Identity
  (`mi-keda`) to read the queue. There is no connection string in a Secret.

### 4.5 Identity & security – no secrets anywhere
| Identity | Where it's used | Roles (scope) | Why |
|---|---|---|---|
| `mi-message-worker` (UAMI) | worker pods via SA `cloudteam/message-worker` | Service Bus **Data Receiver** (queue), Storage Blob **Data Contributor** (account) | least privilege: receive + write |
| `mi-keda` (UAMI) | `keda/keda-operator` | Service Bus **Data Owner** (namespace) | the scaler reads queue runtime properties, which needs Manage rights |
| AKS kubelet identity | pulling images | **AcrPull** (ACR) | no `imagePullSecrets` |
| Jenkins SP | pipeline | Owner (subscription) + **AcrPush**, **Data Sender**, **Blob Data Reader**, tfstate **Blob Data Contributor** | build/push, send test message, verify blob, state |

* `local_auth_enabled = false` on Service Bus → SAS keys are **disabled**, so only Entra ID works.
* ACR `admin_enabled = false`. The tfstate backend uses `use_azuread_auth = true`, so no storage keys are used.
* **Federated identity credential** = a trust rule: "tokens issued by *this AKS OIDC issuer* for *this
  namespace/serviceaccount* may act as *this managed identity*". The `subject` must exactly match
  `system:serviceaccount:<ns>:<sa>`. The namespace and SA name are are Terraform variables that Jenkins
  passes on to helm.
* The container runs non-root (UID 10001), with a read-only root filesystem and all capabilities dropped.

### 4.6 Why Terraform does not run helm/kubernetes
Configuring the kubernetes/helm providers from the outputs of an AKS cluster created in the same Terraform
configuration is a known anti-pattern. During the first `plan` the cluster doesn't exist,
so the provider settings are *unknown*, and later changes to the cluster can break plans. So Terraform declares only `azurerm`. The in-cluster work happens in Jenkins (`deploy-cluster.sh`) after `apply`.
This also keeps the cluster admin kubeconfig out of Terraform state outputs.

### 4.7 Private cluster → variable, default `false`
A private API server is reachable only from inside the VNet. A Jenkins agent outside it can't run `helm` or
`kubectl`, so the pipeline would fail at step 4. It's now `private_cluster_enabled` (default false). To lock
down a public API server, put the Jenkins egress IP in `aks_api_authorized_ip_ranges`.
For production: private cluster + a self-hosted Jenkins agent in the VNet.

### 4.8 Remote state bootstrap (`scripts/bootstrap-backend.sh`)
Terraform can't create its own backend: the backend must exist before `terraform init`. So the script:
1. Reads `resource_group_name`, `storage_account_name`, `container_name` from `backend.hcl` (one source of truth).
2. Creates the RG if it's missing.
3. Creates the storage account if missing (after checking the global name is free), with TLS1.2, no public
   blob access, **blob versioning and soft delete** (protects state from accidental overwrite or deletion).
4. Gives the caller **Storage Blob Data Contributor**, because `use_azuread_auth = true` uses RBAC instead of keys.
5. Creates the container, retrying while the new role assignment propagates.

It is **idempotent**: on the second run every step is skipped. The state key is
`cloudteam-<ENVIRONMENT>.tfstate`, so each environment has separate state.
State locking is automatic with the azurerm backend (blob lease), and Jenkins also has `disableConcurrentBuilds()`.

### 4.9 Python worker choices (`app/main.py`)
* **Peek-lock + complete after upload** = *at-least-once* delivery. The message is never lost: if the pod
  crashes before `complete`, the lock expires (`PT1M`) and the message comes back. After 5 failed tries
  (`max_delivery_count`) it goes to the **dead-letter queue**.
* **`abandon_message` on failure** → the message is released right away instead of after the 1-minute lock.
* **Filename collisions:** two Jobs in the same second would create the same filename. `overwrite=False` makes the
  second upload fail with `ResourceExistsError`. The code waits 1s and tries the next second, so nothing is lost
  or overwritten.
* **UTC** timestamps → the same result on any node or timezone.
* **Body decoding:** Service Bus bodies arrive as a generator of byte chunks. `str(message)` happens to work but
  isn't a documented contract, so the worker joins the bytes and decode UTF-8 (handles the `:)` and any Unicode).
* **Two auth modes:** `DefaultAzureCredential` in Azure. If `*_CONNECTION_STRING` env vars are set (only locally),
  it uses those, which lets the same image run against the emulators.
* Exits with code 1 on error → the Job is marked Failed and retried up to `backoffLimit: 2`.

### 4.10 Docker image (`app/Dockerfile`)
`python:3.13-slim` (small, has glibc so wheels install without compiling). `requirements.txt` is copied
**before** the code, so the pip layer stays cached when only code changes. Non-root user. `PYTHONUNBUFFERED`
sends logs straight to `kubectl logs`. `.dockerignore` keeps the venv and tests out of the image.
Image tag = `<jenkins build number>-<git sha>`, which traces back to both the build and the commit. `latest` is also pushed.

---

## 5. Pipeline stage by stage (`Jenkinsfile`)

| Stage | Command(s) | Why / notes |
|---|---|---|
| Checkout | `checkout scm` | the pipeline is versioned with the code |
| Azure login | `az login --service-principal` with the `azure-sp` credential | the credential binding masks the secret in logs |
| Bootstrap tfstate backend | `scripts/bootstrap-backend.sh` | §4.8 |
| Terraform init & validate | `init -backend-config=backend.hcl -backend-config=key=...`, `fmt -check`, `validate` | partial backend config lets one `backend.hcl` serve all envs |
| Terraform plan | `plan -out=tfplan` (or `-destroy`), plan archived as `tfplan.txt` | reviewers read exactly what will change |
| Approval | `input` (skipped if `AUTO_APPROVE`) | human gate before changing the cloud |
| Terraform apply | `apply tfplan` | applies **exactly** the approved plan, not a fresh one |
| Build & push image | `scripts/build-push.sh` | retries `az acr login` while the new AcrPush role propagates |
| Karpenter + KEDA + ScaledJob | `scripts/deploy-cluster.sh` | all values come from `terraform output`; nothing is hard-coded |
| E2E | `scripts/e2e_test.py --count $MESSAGE_COUNT` | sends the message(s) and waits up to 15 min for the blob(s) (Spot cold start) |
| post failure | prints scaledjob/jobs/pods/nodeclaims/keda logs | diagnosis without logging in |

### `ACTION` = deploy / test / destroy

| Stage | deploy | test | destroy |
|---|---|---|---|
| Checkout, Azure login, Terraform init & validate | ✔ | ✔ (init is needed to read `terraform output`) | ✔ |
| Bootstrap backend, plan, approval, apply | ✔ | – | ✔ (plan `-destroy`) |
| Build & push, Karpenter/KEDA/ScaledJob | ✔ | – | – |
| E2E | ✔ if `RUN_E2E_TEST` | ✔ always | – |

**Why a `test` action instead of testing by hand:** it reuses the Jenkins SP that already has *Data Sender* and
*Blob Data Reader*. Testing by hand would need extra roles on a personal user, because SAS keys are disabled. It also
**verifies** the result (pass/fail with the blob names) instead of only sending, and it takes seconds to a few
minutes because no infra stages run. In `test` mode the stage first checks that the cluster and ScaledJob exist
and fails with "run ACTION=deploy first" if they don't.

**`MESSAGE_COUNT`** (1–50, validated in the Checkout stage). With 1, the exact assignment message is sent. With N>1,
each message gets a suffix `#i/N (run <id>)`. The suffix lets the test match every blob to its own message, and the
run id makes sure blobs from earlier runs are never counted. Sending N at once shows KEDA creating N Jobs in
parallel, Karpenter possibly adding more than one Spot node, and the worker's same-second filename handling
(parallel Jobs can finish in the same second; the worker then takes the next second instead of overwriting).

Terraform authenticates with `ARM_*` env vars (provider **and** backend). `az`/`helm`/`kubectl` use the
`az login` session. `az aks get-credentials --admin` works because `local_account_disabled = false`.
For production, turn local accounts off and use Entra ID RBAC + `kubelogin`.

---

## 6. Local testing (what "locally" proves)

`local/docker-compose.yml` runs:
* **Azure Service Bus Emulator** (official Microsoft image; stores data in a SQL Server container) with the queue
  from `servicebus-config.json`
* **Azurite** for Blob

`run-local-test.ps1` / `.sh`: unit tests → emulators up → `e2e_test.py` sends the message → runs the worker
container once (`--trigger-cmd`, standing in for KEDA) → verifies the blob name format and content.

What this proves: the **image**, the **Python logic**, filename format, and peek-lock/complete behaviour.
What it does **not** prove: Azure RBAC, Workload Identity, KEDA scaling, Karpenter. Those can only be tested in
Azure (or KEDA partly in kind/minikube). The connection strings in `local/` are Microsoft's **public dev
keys**, not secrets.

Unit tests (`app/tests/test_main.py`) mock the Azure clients and cover: filename format, body decoding,
happy path (upload then complete), empty queue, failure → abandon, same-second collision.

---

## 7. Known limitations & production hardening

* **Delivery is at-least-once.** If a pod dies after the upload but before `complete`, the message is processed
  again and a second blob is written. Exactly-once would need dedup (e.g. the message ID as blob name or metadata),
  which conflicts with the required timestamp filename.
* **Cold start.** The first message after idle takes ~2–5 min: KEDA polling + Spot VM provisioning + image pull.
  That is the cost of paying nothing while idle.
* **Spot availability.** Spot capacity can be missing or evicted. Production would add an on-demand fallback
  NodePool with a lower `weight`, and alert on dead-letter queue length.
* **Hardening for production:** private AKS API + a Jenkins agent inside the VNet; AKS local accounts disabled
  (Entra RBAC + kubelogin); pinned chart and provider versions; Jenkins authenticating to Azure with workload
  identity federation (OIDC) instead of an SP secret; ArgoCD for in-cluster apps.

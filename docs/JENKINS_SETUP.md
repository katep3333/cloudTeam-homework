# Jenkins + Azure setup – step by step

Goal: a Jenkins server on your PC (Docker Desktop) that runs the `Jenkinsfile` against your Azure
test subscription, authenticated as a dedicated **service principal**.

```
 Your PC (Docker Desktop)                                  Azure subscription
 ┌──────────────────────────────────────┐   outbound HTTPS  ┌─────────────────────────────┐
 │ jenkins  (az, terraform, helm, ...)  │ ────────────────► │ ARM, ACR, AKS API,          │
 │ docker:dind (builds the image)       │                   │ Service Bus, Storage        │
 └──────────────────────────────────────┘                   └─────────────────────────────┘
          ▲ git clone                     nothing in Azure connects back to your PC
       GitHub (private repo)
```

Order: **1 Git → 2 Azure service principal → 3 Jenkins → 4 credentials → 5 job → 6 first run.**

---

## 1. Put the project in a private GitHub repo

**Why now:** a Jenkins *Pipeline from SCM* job clones the repo on every run, so Jenkins always builds
exactly what's committed. It's also the history you'll submit.

1. On github.com → **New repository** → name e.g. `cloudteam-devops` → **Private** → *no* README/.gitignore
   (the project has its own).
2. In PowerShell, in the project folder:
   ```powershell
   cd "C:\Users\Katya\cloud team project"
   git init -b main
   git add .
   git status            # check: no .venv, no .terraform, no _original_backup, no jenkins/.env
   git commit -m "CloudTeam DevOps project: app, terraform, helm, jenkins"
   git remote add origin https://github.com/<your-user>/cloudteam-devops.git
   git push -u origin main
   ```
3. Make a **GitHub token** for Jenkins (read-only):
   GitHub → Settings → Developer settings → **Fine-grained tokens** → Generate →
   *Repository access: only this repo* → *Permissions: Contents = Read-only* → copy the token.

`.gitattributes` forces LF line endings on `.sh`/`Jenkinsfile`/YAML, so scripts edited on Windows still
run on Linux.

---

## 2. Create the service principal (run it yourself – it uses your Azure login)

**What a service principal is:** an identity for an application (Jenkins) rather than a person. It has
its own ID and secret and its own role assignments, and you can revoke it without touching your account.

```powershell
az login                                   # your own account (Owner on the test subscription)
powershell -ExecutionPolicy Bypass -File jenkins\create-sp.ps1 -SubscriptionId <SUBSCRIPTION_ID>
```

The script:
1. **Selects the subscription.**
2. **Registers resource providers** (AKS, ACR, Service Bus, Storage, Managed Identity, Compute, Network).
   A brand-new subscription doesn't have them registered yet, and the first `terraform apply` would fail.
3. **Shows vCPU quota**:
   * *Total Regional vCPUs*: the AKS system node needs 4 (`Standard_D4as_v6`).
   * **Family quota + regional availability:** a VM size is only usable if its *family* has quota AND the region
     offers it. New subscriptions often have 0 on some families, and Azure still reports quota for families a region
     doesn't offer (e.g. DSv4 has quota in swedencentral but isn't sold there). Check both at once:
     `powershell -ExecutionPolicy Bypass -File .\jenkins\check-vm-sizes.ps1 -Region swedencentral`
     and set `system_vm_size` in `terraform.tfvars` to a size from its list.
   * *Total Regional Low-priority vCPUs*: this is the **Spot quota**. If its limit is **0**, Karpenter can't
     create `ng-spot` nodes and the Jobs stay *Pending*. Request an increase in
     *Portal → Subscriptions → Usage + quotas*, or try another region. Some trial/credit-based subscription
     types don't allow Spot at all. Check this **before** the first run.
4. **Creates `sp-cloudteam-jenkins` with the `Owner` role on the subscription.**
   * Why Owner: Terraform creates **role assignments** (`rbac.tf`, AcrPull in the AKS module), and that needs
     `Microsoft.Authorization/roleAssignments/write`. *Contributor* doesn't include that. The alternative is
     Contributor + *User Access Administrator*: same effect, two roles.
   * Scope is this test subscription only. The secret is valid for 1 year.
5. Prints **Client ID, Client Secret, Tenant ID, Subscription ID**. The secret is shown **once**: paste it
   straight into Jenkins (step 4) and don't save it anywhere else.

The SP gets **no Microsoft Graph (Entra directory) permissions**, and the pipeline doesn't need any.
Terraform only creates ARM resources. The bootstrap script reads the SP's own object id from its access
token instead of calling `az ad ...`. That's least privilege, and an interview-worthy detail.

---

## 3. Start Jenkins

```powershell
cd "C:\Users\Katya\cloud team project\jenkins"
copy .env.example .env
notepad .env                               # set a real admin password
docker compose up -d --build               # first build ~5-10 min (downloads tools + plugins)
docker compose logs -f jenkins             # wait for "Jenkins is fully up and running", Ctrl+C
```
Open **http://localhost:8080** and log in with the admin user from `.env`.

What you just started (`jenkins/`):

| File | Purpose |
|---|---|
| `Dockerfile` | `jenkins/jenkins:lts-jdk21` + az, terraform, kubectl, helm, docker CLI, python3. Tools are part of the image, so every build has the same versions |
| `plugins.txt` | Pipeline, Git, Credentials Binding, **Azure Credentials** (for `azureServicePrincipal(...)`), Timestamper, Stage View, Workspace Cleanup, Configuration-as-Code |
| `casc.yaml` | **Jenkins Configuration as Code**: creates the admin user and disables anonymous access, so there's no setup wizard and the config lives in Git |
| `docker-compose.yml` | `jenkins` + `docker:dind`. The pipeline's `docker build/push` runs in the **Docker-in-Docker** sidecar (TLS-secured), the layout from the official Jenkins Docker guide, so Jenkins never gets your PC's Docker socket. Port is bound to `127.0.0.1` only. Data lives in the `jenkins-home` volume and survives restarts |

Stop: `docker compose stop` · start again: `docker compose start` · remove everything: `docker compose down -v`.

---

## 4. Add the two credentials

*Manage Jenkins → Credentials → System → Global credentials → Add Credentials*

| Kind | ID (must match) | Fields |
|---|---|---|
| **Azure Service Principal** | `azure-sp` | Subscription ID, Client ID, Client Secret, Tenant ID from step 2. Click **Verify Service Principal** → should say *Successfully verified* |
| **Username with password** | `github` | Username = your GitHub user, Password = the fine-grained token |

`azure-sp` is what the Jenkinsfile's `withCredentials([azureServicePrincipal('azure-sp')])` loads. It exposes
`AZURE_CLIENT_ID/SECRET/TENANT_ID/SUBSCRIPTION_ID` to the step, and Jenkins masks the secret in logs.

---

## 5. Create the pipeline job

*New Item →* name `cloudteam-pipeline` *→ Pipeline → OK*, then in **Pipeline**:
* Definition: **Pipeline script from SCM**
* SCM: **Git**, Repository URL `https://github.com/<you>/cloudteam-devops.git`, Credentials: `github`
* Branch: `*/main` · Script Path: `Jenkinsfile` → **Save**

Click **Build Now** once. That first run only makes Jenkins read the `parameters { }` block (it may fail or do
little, which is expected). After it, the button changes to **Build with Parameters**.

---

## 6. Before the first real run: make the global names unique

These names must be unique across **all of Azure**. Add your initials or a short random suffix, then commit and push:

| File | Setting | Becomes |
|---|---|---|
| `Terraform/backend.hcl` | `storage_account_name = "ktfstate"` | e.g. `katetfstate7x2` (3-24, lowercase+digits) |
| `Terraform/terraform.tfvars` | `acr_name = "homeworkreg"` | e.g. `katehwreg` → `katehwregtest` |
| `Terraform/terraform.tfvars` | `storage_account_name = "homeworkstorage"` | e.g. `katehwstore` → `katehwstoretest` |
| `Terraform/terraform.tfvars` | `servicebus_namespace_name = "homeworkbus"` | e.g. `kate-hw-bus` → `kate-hw-bus-test` |

Also confirm that AKS `1.36` is offered in the region: `az aks get-versions -l swedencentral -o table`. If it
isn't, set `kubernetes_version` to a listed version.

## 7. First run

**Build with Parameters**: `ACTION=deploy`, `ENVIRONMENT=test`, `AUTO_APPROVE` unchecked, rest default.

1. Bootstrap creates the tfstate RG/storage/container.
2. Plan → the job **pauses at "Approval"**: open the archived `tfplan.txt`, check it, click **Apply**.
3. Apply takes ~10-15 min (AKS is the slow part). Then build, helm deploy, and the E2E test (first message
   ~3-5 min because of the Spot node cold start).

Afterwards: `ACTION=test` (with `MESSAGE_COUNT=5` for the parallel demo) as often as you like, then
**`ACTION=destroy` when you're done**, so the cluster isn't left running and costing money.

### If something fails
| Symptom | Likely cause / fix |
|---|---|
| `AuthorizationFailed ... roleAssignments/write` | SP is Contributor, not Owner → re-run step 2 or add *User Access Administrator* |
| `MissingSubscriptionRegistration` | provider not registered → re-run step 2 (script registers them) |
| `StorageAccountAlreadyTaken` / ACR name taken | step 6 |
| E2E times out, pods `Pending`, `kubectl get nodeclaims` shows errors | Spot quota 0 / no Spot capacity → quota increase, or another region/SKU family in `helm/ng-spot-nodepool/values.yaml` |
| 403 right after apply (ACR push / send message) | RBAC propagation, scripts retry automatically; re-run with `ACTION=test` if it outlasts the retries |
| `docker: Cannot connect to the Docker daemon` | `docker compose ps`: the `docker` (dind) container must be running |

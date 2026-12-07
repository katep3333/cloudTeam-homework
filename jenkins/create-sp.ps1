# Creates the service principal Jenkins uses, and checks the subscription is ready for the project.
# Run in PowerShell AFTER `az login` with your own account (you need Owner on the subscription):
#   powershell -ExecutionPolicy Bypass -File jenkins\create-sp.ps1 -SubscriptionId <id>
param(
    [Parameter(Mandatory = $true)] [string] $SubscriptionId,
    [string] $SpName   = "sp-cloudteam-jenkins",
    [string] $Location = "swedencentral"
)
$ErrorActionPreference = "Stop"

Write-Host "== 1. Select subscription"
az account set --subscription $SubscriptionId
az account show --query "{name:name, id:id, tenant:tenantId, user:user.name}" -o table

Write-Host "`n== 2. Register resource providers the project uses (idempotent, can take a few minutes)"
$providers = @(
  "Microsoft.ContainerService",   # AKS (+ Node Auto-Provisioning)
  "Microsoft.ContainerRegistry",  # ACR
  "Microsoft.ServiceBus",
  "Microsoft.Storage",
  "Microsoft.ManagedIdentity",    # user-assigned identities + federated credentials
  "Microsoft.Compute",            # VMs / Spot VMs behind AKS
  "Microsoft.Network"
)
foreach ($p in $providers) {
  az provider register --namespace $p --wait | Out-Null
  Write-Host ("   {0,-30} {1}" -f $p, (az provider show -n $p --query registrationState -o tsv))
}

Write-Host "`n== 3. vCPU quota in $Location (the project needs ~4 regular + ~2-4 Spot vCPUs)"
az vm list-usage --location $Location `
  --query "[?name.value=='cores' || name.value=='lowPriorityCores' || name.value=='standardDav6Family'].{quota:localName, used:currentValue, limit:limit}" `
  -o table
Write-Host "   'Total Regional Low-priority vCPUs' = Spot quota. If its limit is 0, Spot VMs can't start:"
Write-Host "   request an increase in Portal > Subscriptions > Usage + quotas (or the pipeline's Jobs stay Pending)."

Write-Host "`n== 4. Create service principal '$SpName' with Owner on the subscription"
Write-Host "   (Owner because Terraform creates role assignments; Contributor alone cannot.)"
$sp = az ad sp create-for-rbac `
        --name $SpName `
        --role Owner `
        --scopes "/subscriptions/$SubscriptionId" `
        --years 1 `
        -o json | ConvertFrom-Json

Write-Host "`n================  COPY THESE INTO JENKINS (kind: Azure Service Principal, ID: azure-sp)  ================"
Write-Host ("Subscription ID : {0}" -f $SubscriptionId)
Write-Host ("Client ID       : {0}" -f $sp.appId)
Write-Host ("Client Secret   : {0}" -f $sp.password)
Write-Host ("Tenant ID       : {0}" -f $sp.tenant)
Write-Host "==========================================================================================================="
Write-Host "The secret is shown ONCE. Paste it into Jenkins; do not save it in a file or in the repo."
Write-Host "Lost it? Rotate with:  az ad sp credential reset --id $($sp.appId)"

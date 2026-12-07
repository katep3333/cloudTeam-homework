#complete environment configuration

########################################################
##########         azure Configuration        ##########
########################################################
location = "swedencentral" # westeurope rejects new subscriptions (RequestDisallowedByAzure)
# subscription_id is injected by Jenkins: TF_VAR_subscription_id

########################################################
##########          ENV Configuration         ##########
########################################################
environment         = "test" # lowercase: it is part of storage/ACR names
resource_group_name = "kates-homework"

########################################################
##########           ACR Configuration        ##########
########################################################
acr_name = "homeworkreg" # -> homeworkregtest (alphanumeric only)
acr_sku  = "Basic"

########################################################
##########       Servicebus Configuration     ##########
########################################################
servicebus_namespace_name = "homeworkbus" # -> homeworkbus-test
servicebus_sku            = "Basic"
servicebus_queue_name     = "homeworkqueue"

########################################################
##########         Storage Configuration      ##########
########################################################
storage_account_name = "homeworkstorage" # -> homeworkstoragetest (3-24, lowercase alphanumeric)
container_name       = "homeworkcon"
storage_account_tier = "Standard"
replication_type     = "LRS"
storage_account_kind = "StorageV2"

########################################################
##########           AKS Configuration        ##########
########################################################
system_node_count            = 1
system_vm_size               = "Standard_D4as_v6" # offered in swedencentral + covered by quota (jenkins/check-vm-sizes.ps1)
kubernetes_version           = "1.36"
aks_sku_tier                 = "Free"
private_cluster_enabled      = false
aks_api_authorized_ip_ranges = [] # e.g. ["<jenkins-egress-ip>/32"]

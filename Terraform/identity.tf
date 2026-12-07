# Worker Managed Identity (used by the ScaledJob pods via Workload Identity)
resource "azurerm_user_assigned_identity" "worker" {
  name                = "mi-message-worker"
  resource_group_name = azurerm_resource_group.kates-homework.name
  location            = var.location
  tags                = local.tags
}

# KEDA Managed Identity (used by keda-operator to read the queue length)
resource "azurerm_user_assigned_identity" "keda" {
  name                = "mi-keda"
  resource_group_name = azurerm_resource_group.kates-homework.name
  location            = var.location
  tags                = local.tags
}

# Worker Federated Identity: trusts tokens of SA <app_namespace>/<app_service_account>
resource "azurerm_federated_identity_credential" "worker" {
  name                      = "fic-message-worker"
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = module.aks.oidc_issuer_url # was a quoted string before -> literal text, broke WI
  user_assigned_identity_id = azurerm_user_assigned_identity.worker.id
  subject                   = "system:serviceaccount:${var.app_namespace}:${var.app_service_account}"
}

# KEDA Federated Identity: trusts tokens of SA keda/keda-operator (KEDA helm chart default)
resource "azurerm_federated_identity_credential" "keda" {
  name                      = "fic-keda"
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = module.aks.oidc_issuer_url
  user_assigned_identity_id = azurerm_user_assigned_identity.keda.id
  subject                   = "system:serviceaccount:${var.keda_namespace}:keda-operator"
}

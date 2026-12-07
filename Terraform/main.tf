locals {
  # tags to add to all resources
  tags = {
    terraform   = "true"
    environment = var.environment
    project     = "cloudteam-homework"
  }
}

resource "azurerm_resource_group" "kates-homework" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

module "acr" {
  source = "./modules/acr"

  environment         = var.environment
  acr_name            = var.acr_name
  resource_group_name = azurerm_resource_group.kates-homework.name
  location            = var.location
  acr_sku             = var.acr_sku
  tags                = local.tags
}

module "storage" {
  source = "./modules/storage"

  environment          = var.environment
  resource_group_name  = azurerm_resource_group.kates-homework.name
  location             = var.location
  storage_account_name = var.storage_account_name
  storage_account_tier = var.storage_account_tier
  replication_type     = var.replication_type
  storage_account_kind = var.storage_account_kind
  container_name       = var.container_name
  tags                 = local.tags
}

module "servicebus" {
  source = "./modules/servicebus"

  environment               = var.environment
  resource_group_name       = azurerm_resource_group.kates-homework.name
  location                  = var.location
  servicebus_namespace_name = var.servicebus_namespace_name
  servicebus_queue_name     = var.servicebus_queue_name
  servicebus_sku            = var.servicebus_sku
  tags                      = local.tags
}

module "aks" {
  source = "./modules/aks"

  resource_group_name = azurerm_resource_group.kates-homework.name
  environment         = var.environment
  tags                = local.tags
  location            = var.location

  kubernetes_version      = var.kubernetes_version
  system_node_count       = var.system_node_count
  system_vm_size          = var.system_vm_size
  sku_tier                = var.aks_sku_tier
  private_cluster_enabled = var.private_cluster_enabled
  authorized_ip_ranges    = var.aks_api_authorized_ip_ranges
  acr_id                  = module.acr.container_registry_id
}

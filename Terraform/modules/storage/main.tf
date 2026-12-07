locals {
  # Storage account names: 3-24 chars, lowercase letters and digits only, globally unique
  storage_account_name = substr(lower(replace("${var.storage_account_name}${var.environment}", "/[^a-zA-Z0-9]/", "")), 0, 24)
  # Container names: lowercase letters, digits, single hyphens
  container_name = lower("${var.container_name}-${var.environment}")
}

resource "azurerm_storage_account" "kates-storage" {
  name                            = local.storage_account_name
  resource_group_name             = var.resource_group_name
  location                        = var.location
  account_tier                    = var.storage_account_tier
  account_replication_type        = var.replication_type
  account_kind                    = var.storage_account_kind
  access_tier                     = "Hot"
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"
  tags                            = var.tags
}

resource "azurerm_storage_container" "kates-container" {
  name                  = local.container_name
  storage_account_id    = azurerm_storage_account.kates-storage.id
  container_access_type = "private"
}

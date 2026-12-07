resource "azurerm_servicebus_namespace" "katesb" {
  name                = "${var.servicebus_namespace_name}-${var.environment}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = var.servicebus_sku
  local_auth_enabled  = false # Entra ID only - no SAS keys anywhere
  tags                = var.tags
}

resource "azurerm_servicebus_queue" "katesqueue" {
  name         = "${var.servicebus_queue_name}-${var.environment}"
  namespace_id = azurerm_servicebus_namespace.katesb.id

  partitioning_enabled                 = false
  lock_duration                        = "PT1M"
  max_delivery_count                   = 5
  default_message_ttl                  = "P1D"
  dead_lettering_on_message_expiration = true
  max_size_in_megabytes                = 1024
}

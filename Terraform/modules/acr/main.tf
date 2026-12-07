locals {
  # ACR names: 5-50 chars, alphanumeric only, globally unique
  acr_name = lower(replace("${var.acr_name}${var.environment}", "/[^a-zA-Z0-9]/", ""))
}

resource "azurerm_container_registry" "acr" {
  name                = local.acr_name
  resource_group_name = var.resource_group_name
  location            = var.location
  sku                 = var.acr_sku
  admin_enabled       = false # AKS pulls with kubelet identity (AcrPull), Jenkins pushes with AcrPush
  tags                = var.tags
}

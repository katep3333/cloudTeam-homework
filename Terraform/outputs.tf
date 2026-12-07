# Jenkins reads these with `terraform output -json` and feeds them to helm.

output "resource_group_name" {
  value = azurerm_resource_group.kates-homework.name
}

output "acr_login_server" {
  value = module.acr.container_registry_login_server
}

output "acr_name" {
  value = module.acr.container_registry_name
}

output "aks_cluster_name" {
  value = module.aks.cluster_name
}

output "storage_account_name" {
  value = module.storage.storage_account_name
}

output "storage_container_name" {
  value = module.storage.storage_container_name
}

output "primary_blob_endpoint" {
  value = module.storage.primary_blob_endpoint
}

output "servicebus_namespace_name" {
  value = module.servicebus.servicebus_namespace_name
}

output "servicebus_fqdn" {
  value = "${module.servicebus.servicebus_namespace_name}.servicebus.windows.net"
}

output "servicebus_queue_name" {
  value = module.servicebus.servicebus_queue_name
}

output "worker_identity_client_id" {
  value = azurerm_user_assigned_identity.worker.client_id
}

output "keda_identity_client_id" {
  value = azurerm_user_assigned_identity.keda.client_id
}

output "tenant_id" {
  value = azurerm_user_assigned_identity.keda.tenant_id
}

output "app_namespace" {
  value = var.app_namespace
}

output "app_service_account" {
  value = var.app_service_account
}

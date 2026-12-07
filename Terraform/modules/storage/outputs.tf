output "storage_account_id" {
  description = "The ID of the Storage Account."
  value       = azurerm_storage_account.kates-storage.id
}

output "storage_account_name" {
  description = "The name of the Storage Account."
  value       = azurerm_storage_account.kates-storage.name
}

output "primary_blob_endpoint" {
  description = "The endpoint URL for blob storage in the primary location."
  value       = azurerm_storage_account.kates-storage.primary_blob_endpoint
}

output "storage_container_id" {
  description = "The ID of the Storage Container."
  value       = azurerm_storage_container.kates-container.id
}

output "storage_container_name" {
  description = "The name of the Storage Container."
  value       = azurerm_storage_container.kates-container.name
}
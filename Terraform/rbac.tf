############################################################
# Data-plane RBAC.
# Service Bus has local_auth_enabled = false, so EVERYTHING
# (worker, KEDA, Jenkins test step) needs Entra ID roles.
############################################################

# --- Worker: read messages + write blobs ---
resource "azurerm_role_assignment" "worker_sb_receiver" {
  scope                = module.servicebus.servicebus_queue_id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = azurerm_user_assigned_identity.worker.principal_id
}

resource "azurerm_role_assignment" "worker_blob_contributor" {
  scope                = module.storage.storage_account_id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.worker.principal_id
}

# --- KEDA: the Service Bus scaler reads queue runtime properties (message count),
#     which requires Manage rights -> Data Owner (see KEDA azure-servicebus scaler docs).
resource "azurerm_role_assignment" "keda_sb_owner" {
  scope                = module.servicebus.servicebus_namespace_id
  role_definition_name = "Azure Service Bus Data Owner"
  principal_id         = azurerm_user_assigned_identity.keda.principal_id
}

# --- Pipeline identity (whoever runs terraform = Jenkins SP):
#     push images, send the test message, verify the blob.
resource "azurerm_role_assignment" "pipeline_acr_push" {
  scope                = module.acr.container_registry_id
  role_definition_name = "AcrPush"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "pipeline_sb_sender" {
  scope                = module.servicebus.servicebus_queue_id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "pipeline_blob_reader" {
  scope                = module.storage.storage_account_id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = data.azurerm_client_config.current.object_id
}

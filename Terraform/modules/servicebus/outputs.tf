output "servicebus_namespace_id" {
  value = azurerm_servicebus_namespace.katesb.id
}

output "servicebus_namespace_name" {
  value = azurerm_servicebus_namespace.katesb.name
}

output "servicebus_endpoint" {
  value = azurerm_servicebus_namespace.katesb.endpoint
}

output "servicebus_queue_id" {
  value = azurerm_servicebus_queue.katesqueue.id
}

output "servicebus_queue_name" {
  value = azurerm_servicebus_queue.katesqueue.name
}
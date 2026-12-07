variable "environment" {
  description = "The deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "location" {
  description = "The location/region for the resource"
  type        = string
}

variable "resource_group_name" {
  description = "The name of the resource group for the Servicebus"
  type        = string
}

variable "servicebus_namespace_name" {
  description = "The name of the servicebus namespace"
  type        = string
}

variable "servicebus_queue_name" {
  description = "The name of the servicebus queue"
  type        = string
}

variable "servicebus_sku" {
  description = "The servicebus namespace sku"
  type        = string

}

variable "tags" {
  type    = map(string)
  default = {}
}

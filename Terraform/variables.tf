variable "subscription_id" {
  description = "The id of the subscription (pass via TF_VAR_subscription_id in Jenkins)"
  type        = string
}

variable "environment" {
  description = "The deployment environment (e.g., dev, test, prod). Lowercase - it is used in resource names."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.environment))
    error_message = "environment must be 2-8 lowercase letters/digits (it ends up in storage/ACR names)."
  }
}

variable "location" {
  description = "The location/region for the resources"
  type        = string
}

variable "resource_group_name" {
  description = "The name of the resource group for the resources"
  type        = string
}

########## ACR ##########
variable "acr_name" {
  description = "ACR name prefix. Alphanumeric only; environment is appended. Must be globally unique."
  type        = string
}

variable "acr_sku" {
  type    = string
  default = "Basic"
}

########## Storage ##########
variable "storage_account_name" {
  description = "Storage account name prefix. Lowercase alphanumeric; environment is appended (max 24 chars total). Globally unique."
  type        = string
}

variable "container_name" {
  description = "The name of the blob container"
  type        = string
}

variable "storage_account_tier" {
  type    = string
  default = "Standard"
}

variable "replication_type" {
  type    = string
  default = "LRS"
}

variable "storage_account_kind" {
  type    = string
  default = "StorageV2"
}

########## Service Bus ##########
variable "servicebus_namespace_name" {
  description = "Service Bus namespace prefix (globally unique)"
  type        = string
}

variable "servicebus_queue_name" {
  type = string
}

variable "servicebus_sku" {
  type    = string
  default = "Basic"
}

########## AKS ##########
variable "kubernetes_version" {
  type = string
}

variable "system_node_count" {
  type = number
}

variable "system_vm_size" {
  type = string
}

variable "aks_sku_tier" {
  description = "Free is enough for a test cluster; Standard adds the uptime SLA (paid)"
  type        = string
  default     = "Free"
}

variable "private_cluster_enabled" {
  description = "Private API server. Keep false unless the Jenkins agent runs inside the VNet."
  type        = bool
  default     = false
}

variable "aks_api_authorized_ip_ranges" {
  description = "CIDRs allowed to reach the AKS API server (e.g. Jenkins egress IP). Empty = open."
  type        = list(string)
  default     = []
}

########## Workload ##########
variable "app_namespace" {
  description = "Kubernetes namespace of the message worker (must match the helm release namespace)"
  type        = string
  default     = "cloudteam"
}

variable "app_service_account" {
  description = "Kubernetes service account of the message worker (must match helm values)"
  type        = string
  default     = "message-worker"
}

variable "keda_namespace" {
  type    = string
  default = "keda"
}

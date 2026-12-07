variable "environment" {
  description = "The deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "location" {
  description = "The location/region for resource"
  type        = string
}

variable "resource_group_name" {
  description = "The name of the resource group for the AKS cluster"
  type        = string
}

variable "system_node_count" {
  description = "Node count for the system node pool"
  type        = number
}

variable "system_vm_size" {
  description = "VM size for the system node pool"
  default     = "Standard_D4as_v6"
  type        = string
}

variable "acr_id" {
  description = "The Azure Container Registry resource ID"
  type        = string
}

variable "kubernetes_version" {
  description = "The version of Kubernetes to use for the AKS cluster"
  default     = "1.36"
  type        = string
}

variable "sku_tier" {
  type    = string
  default = "Free"
}

variable "private_cluster_enabled" {
  type    = bool
  default = false
}

variable "authorized_ip_ranges" {
  type    = list(string)
  default = []
}

variable "tags" {
  description = "A map of tags to add to all resources"
  type        = map(string)
  default     = {}
}

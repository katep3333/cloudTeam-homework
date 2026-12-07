variable "environment" {
  description = "The deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "location" {
  description = "The location/region for the resource"
  type        = string
}

variable "resource_group_name" {
  description = "The name of the resource group for the ACR"
  type        = string
}

variable "acr_sku" {
  type    = string
  default = "Basic"
}

variable "acr_name" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

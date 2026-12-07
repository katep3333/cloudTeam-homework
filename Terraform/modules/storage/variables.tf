variable "environment" {
  description = "The deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "location" {
  description = "The location/region for the resource"
  type        = string
}

variable "resource_group_name" {
  description = "The name of the resource group for the Storage account"
  type        = string
}

variable "storage_account_name" {
  description = "The naame og the Storage Account"
  type        = string

}

variable "container_name" {
  description = "The name of the container created in the Storage Account"
  type        = string

}

variable "storage_account_tier" {
  description = "The tier of the storage account"
  type        = string
}

variable "replication_type" {
  description = "The storage account replication_type"
  type        = string
}

variable "storage_account_kind" {
  description = "The storage account kind setting"
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

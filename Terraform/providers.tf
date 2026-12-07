terraform {
  required_version = ">= 1.17.3"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.15.0"
    }
  }
}

provider "azurerm" {
  features {}

  subscription_id = var.subscription_id
}

# NOTE: no kubernetes/helm providers on purpose.
# Configuring them from the outputs of a cluster created in the same run is a known
# Terraform anti-pattern (provider config can't depend on unknown values during plan).
# Everything in-cluster (Karpenter NodePool, KEDA, ScaledJob) is deployed by Jenkins
# with helm after `terraform apply` — see scripts/deploy-cluster.sh.

data "azurerm_client_config" "current" {}

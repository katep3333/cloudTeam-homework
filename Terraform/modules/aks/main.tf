resource "azurerm_kubernetes_cluster" "aks" {
  name                    = "k8s-${var.environment}"
  location                = var.location
  resource_group_name     = var.resource_group_name
  dns_prefix              = "k8s-${var.environment}"
  kubernetes_version      = var.kubernetes_version
  private_cluster_enabled = var.private_cluster_enabled
  local_account_disabled  = false # Jenkins uses `az aks get-credentials --admin`
  node_os_upgrade_channel = "None"
  sku_tier                = var.sku_tier

  dynamic "api_server_access_profile" {
    for_each = length(var.authorized_ip_ranges) > 0 && !var.private_cluster_enabled ? [1] : []
    content {
      authorized_ip_ranges = var.authorized_ip_ranges
    }
  }

  # Workload Identity: pods exchange their SA token for an Entra ID token
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # System pool hosts KEDA / CoreDNS / NAP-Karpenter controllers. Workloads go to ng-spot.
  default_node_pool {
    name                 = "systempool"
    node_count           = var.system_node_count
    vm_size              = var.system_vm_size
    auto_scaling_enabled = false

    # matches the AKS default so it is not shown as a change on every apply
    upgrade_settings {
      max_surge = "10%"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  # Node Auto-Provisioning = AKS-managed Karpenter.
  # default_node_pools = "None": no default NodePools; we create only "ng-spot" (helm/ng-spot-nodepool).
  node_provisioning_profile {
    mode               = "Auto"
    default_node_pools = "None"
  }

  # NAP requirements: Azure CNI overlay + Cilium dataplane
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }

  tags = var.tags
}

resource "azurerm_role_assignment" "acr_pull" {
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
}

output "cluster_id" {
  value       = azurerm_kubernetes_cluster.aks.id
  description = "The ID of the AKS cluster"
}

output "cluster_name" {
  value       = azurerm_kubernetes_cluster.aks.name
  description = "The name of the AKS cluster"
}

output "oidc_issuer_url" {
  description = "The AKS OIDC issuer URL (used by the federated identity credentials)"
  value       = azurerm_kubernetes_cluster.aks.oidc_issuer_url
}

output "kubelet_object_id" {
  value = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
}

# kubeconfig is intentionally NOT exported: Jenkins fetches it with `az aks get-credentials`,
# which keeps cluster admin certs out of terraform outputs/logs.

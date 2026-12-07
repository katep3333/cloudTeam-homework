#!/usr/bin/env bash
# In-cluster setup, all values come from `terraform output`:
#   1. kubeconfig
#   2. Karpenter: AKS Node Auto-Provisioning (managed Karpenter) is enabled by Terraform;
#      verify its CRDs, then create the "ng-spot" Spot NodePool + AKSNodeClass
#   3. KEDA (helm) with Azure Workload Identity for the operator
#   4. message-worker ScaledJob (helm)
#
# Env: IMAGE_REPOSITORY, IMAGE_TAG (or ./image.env from build-push.sh), KEDA_VERSION (optional pin)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="terraform -chdir=$ROOT/Terraform"
out() { $TF output -raw "$1"; }

[[ -f "$ROOT/image.env" ]] && source "$ROOT/image.env"
: "${IMAGE_REPOSITORY:?IMAGE_REPOSITORY not set (run build-push.sh first)}"
: "${IMAGE_TAG:?IMAGE_TAG not set}"

RG="$(out resource_group_name)"
AKS="$(out aks_cluster_name)"
TENANT_ID="$(out tenant_id)"
KEDA_CLIENT_ID="$(out keda_identity_client_id)"
WORKER_CLIENT_ID="$(out worker_identity_client_id)"
SB_FQDN="$(out servicebus_fqdn)"
SB_QUEUE="$(out servicebus_queue_name)"
BLOB_URL="$(out primary_blob_endpoint)"
CONTAINER="$(out storage_container_name)"
APP_NS="$(out app_namespace)"
APP_SA="$(out app_service_account)"
KEDA_NS="keda"

echo "=== 1/4 kubeconfig for $AKS"
az aks get-credentials --resource-group "$RG" --name "$AKS" --admin --overwrite-existing
kubectl get nodes -o wide

echo "=== 2/4 Karpenter (AKS NAP) -> NodePool ng-spot"
for crd in nodepools.karpenter.sh aksnodeclasses.karpenter.azure.com; do
  for i in $(seq 1 30); do
    kubectl get crd "$crd" >/dev/null 2>&1 && { echo "   CRD $crd present"; break; }
    [[ $i -eq 30 ]] && { echo "ERROR: CRD $crd missing - is node_provisioning_profile.mode=Auto applied?" >&2; exit 1; }
    sleep 10
  done
done
helm upgrade --install ng-spot "$ROOT/helm/ng-spot-nodepool" --wait
kubectl get nodepools.karpenter.sh,aksnodeclasses.karpenter.azure.com

echo "=== 3/4 KEDA"
helm repo add kedacore https://kedacore.github.io/charts --force-update >/dev/null
helm repo update kedacore >/dev/null
helm upgrade --install keda kedacore/keda \
  --namespace "$KEDA_NS" --create-namespace \
  ${KEDA_VERSION:+--version "$KEDA_VERSION"} \
  --set podIdentity.azureWorkload.enabled=true \
  --set podIdentity.azureWorkload.clientId="$KEDA_CLIENT_ID" \
  --set podIdentity.azureWorkload.tenantId="$TENANT_ID" \
  --wait --timeout 10m
kubectl -n "$KEDA_NS" rollout status deploy/keda-operator --timeout=5m

echo "=== 4/4 message-worker ScaledJob ($IMAGE_REPOSITORY:$IMAGE_TAG)"
helm upgrade --install message-worker "$ROOT/helm/message-worker" \
  --namespace "$APP_NS" --create-namespace \
  --set image.repository="$IMAGE_REPOSITORY" \
  --set image.tag="$IMAGE_TAG" \
  --set serviceAccount.name="$APP_SA" \
  --set azure.tenantId="$TENANT_ID" \
  --set azure.workerClientId="$WORKER_CLIENT_ID" \
  --set azure.serviceBusNamespace="$SB_FQDN" \
  --set azure.queueName="$SB_QUEUE" \
  --set azure.storageAccountUrl="$BLOB_URL" \
  --set azure.containerName="$CONTAINER" \
  --wait

# KEDA marks the ScaledJob Ready once it can talk to the scaler (validates KEDA's identity/RBAC)
kubectl -n "$APP_NS" wait scaledjob/message-worker --for=condition=Ready --timeout=5m
kubectl -n "$APP_NS" get scaledjob,triggerauthentication
echo ">> cluster configured"

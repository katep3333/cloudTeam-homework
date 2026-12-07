#!/usr/bin/env bash
# Idempotently creates the Terraform remote-state backend described in Terraform/backend.hcl:
#   resource group -> storage account -> blob container -> RBAC for the caller.
# Safe to run on every pipeline execution.
#
# Usage: scripts/bootstrap-backend.sh [path/to/backend.hcl] [location]
set -euo pipefail

BACKEND_FILE="${1:-Terraform/backend.hcl}"
LOCATION="${2:-${TFSTATE_LOCATION:-swedencentral}}"

# --- parse `key = "value"` pairs from backend.hcl ---
hcl_value() {
  sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([^\"#]*)\"?.*/\1/p" "$BACKEND_FILE" | head -n1 | tr -d '[:space:]'
}

RG="$(hcl_value resource_group_name)"
SA="$(hcl_value storage_account_name)"
CONTAINER="$(hcl_value container_name)"

for v in RG SA CONTAINER; do
  [[ -n "${!v}" ]] || { echo "ERROR: could not read $v from $BACKEND_FILE" >&2; exit 1; }
done
echo ">> tfstate backend: rg=$RG account=$SA container=$CONTAINER location=$LOCATION"

# --- resource group ---
if [[ "$(az group exists --name "$RG")" == "true" ]]; then
  echo ">> resource group $RG exists"
else
  echo ">> creating resource group $RG"
  az group create --name "$RG" --location "$LOCATION" --tags purpose=tfstate -o none
fi

# --- storage account ---
if az storage account show --name "$SA" --resource-group "$RG" -o none 2>/dev/null; then
  echo ">> storage account $SA exists"
else
  avail="$(az storage account check-name --name "$SA" --query nameAvailable -o tsv)"
  if [[ "$avail" != "true" ]]; then
    echo "ERROR: storage account name '$SA' is taken globally (or invalid). Change it in $BACKEND_FILE." >&2
    exit 1
  fi
  echo ">> creating storage account $SA"
  az storage account create \
    --name "$SA" --resource-group "$RG" --location "$LOCATION" \
    --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --tags purpose=tfstate -o none
  # protect state files from accidental deletes/overwrites
  az storage account blob-service-properties update \
    --account-name "$SA" --resource-group "$RG" \
    --enable-versioning true --enable-delete-retention true --delete-retention-days 7 -o none
fi

SA_ID="$(az storage account show --name "$SA" --resource-group "$RG" --query id -o tsv)"

# --- RBAC: backend.hcl uses use_azuread_auth=true, so the caller needs a data-plane role ---
# The caller's object id is read from the `oid` claim of its own ARM access token.
# This avoids `az ad ...` commands, which need Microsoft Graph permissions that a
# freshly created service principal does NOT have.
CALLER_ID="$(az account get-access-token --query accessToken -o tsv | python3 -c '
import base64, json, sys
payload = sys.stdin.read().strip().split(".")[1]
payload += "=" * (-len(payload) % 4)
print(json.loads(base64.urlsafe_b64decode(payload))["oid"])
')"
if [[ "$(az account show --query user.type -o tsv)" == "servicePrincipal" ]]; then
  PTYPE=ServicePrincipal
else
  PTYPE=User
fi
echo ">> caller object id: $CALLER_ID ($PTYPE)"

# --fill-principal-name false: again, no Graph lookups
has_role="$(az role assignment list --scope "$SA_ID" --role "Storage Blob Data Contributor" \
  --fill-principal-name false --query "length([?principalId=='$CALLER_ID'])" -o tsv)"
if [[ "$has_role" == "0" ]]; then
  echo ">> granting Storage Blob Data Contributor on $SA to caller ($PTYPE)"
  az role assignment create --assignee-object-id "$CALLER_ID" --assignee-principal-type "$PTYPE" \
    --role "Storage Blob Data Contributor" --scope "$SA_ID" -o none
  NEW_ROLE=1
fi

# --- container (data plane; retry while a fresh role assignment propagates) ---
for i in $(seq 1 20); do
  if az storage container create --name "$CONTAINER" --account-name "$SA" --auth-mode login -o none 2>/dev/null; then
    echo ">> container $CONTAINER ready"
    exit 0
  fi
  [[ -n "${NEW_ROLE:-}" ]] || [[ $i -le 2 ]] || break
  echo "   waiting for RBAC propagation ($i/20)..."; sleep 15
done
echo "ERROR: could not create/verify container $CONTAINER" >&2
exit 1

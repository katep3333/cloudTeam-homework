#!/usr/bin/env bash
# Build the worker image and push it to ACR.
#   ACR_NAME   - registry name (default: terraform output acr_name)
#   IMAGE_TAG  - tag (default: git short sha, else timestamp)
#   BUILD_MODE - "docker" (local docker build + push, default) or "acr" (az acr build, no docker daemon needed)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="terraform -chdir=$ROOT/Terraform"

ACR_NAME="${ACR_NAME:-$($TF output -raw acr_name)}"
LOGIN_SERVER="$(az acr show --name "$ACR_NAME" --query loginServer -o tsv)"
IMAGE_NAME="${IMAGE_NAME:-message-worker}"
IMAGE_TAG="${IMAGE_TAG:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || date +%Y%m%d%H%M%S)}"
BUILD_MODE="${BUILD_MODE:-docker}"
IMAGE="$LOGIN_SERVER/$IMAGE_NAME"

echo ">> building $IMAGE:$IMAGE_TAG (mode=$BUILD_MODE)"

if [[ "$BUILD_MODE" == "acr" ]]; then
  az acr build --registry "$ACR_NAME" --image "$IMAGE_NAME:$IMAGE_TAG" --image "$IMAGE_NAME:latest" "$ROOT/app"
else
  docker build -t "$IMAGE:$IMAGE_TAG" -t "$IMAGE:latest" "$ROOT/app"
  # AcrPush was granted by terraform moments ago - retry while RBAC propagates
  for i in $(seq 1 10); do
    az acr login --name "$ACR_NAME" && break
    echo "   acr login failed, retrying ($i/10)..."; sleep 15
  done
  docker push "$IMAGE:$IMAGE_TAG"
  docker push "$IMAGE:latest"
fi

echo ">> pushed $IMAGE:$IMAGE_TAG"
# hand the values to the next pipeline stage
printf 'IMAGE_REPOSITORY=%s\nIMAGE_TAG=%s\n' "$IMAGE" "$IMAGE_TAG" > "$ROOT/image.env"

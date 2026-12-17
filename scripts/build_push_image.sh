#!/usr/bin/env bash
# Build and push one DriveWell container image. Terraform calls this from terraform/ecr_images.tf;
# you can also run it by hand.
#   usage: build_push_image.sh <agent|embedding> <ecr_repo_url> <tag> <region> [--no-push]
#
# agent     -> linux/arm64 (AgentCore Runtime requirement). Built WITHOUT emulation: dependencies are
#              downloaded for aarch64 on the host and the Dockerfile only uses COPY.
# embedding -> linux/amd64 (Lambda x86_64). The BGE model is baked in at build time.
#
# Cloudflare WARP / TLS-inspecting proxies: if /etc/ssl/certs/ca-certificates.crt (or $DW_CA_BUNDLE)
# exists, it is passed to pip as the CA bundle and to the Docker build as a BuildKit secret.
# WARP also replaces the host DNS resolver with one that containers on Docker's bridge network cannot
# reach (pip fails with "[Errno 16] Device or resource busy"), so RUN steps use the host network by
# default. Set DW_BUILD_NETWORK=default to use the bridge network instead.
set -euo pipefail

KIND="${1:?kind (agent|embedding)}"
REPO_URL="${2:?ecr repo url}"
TAG="${3:?tag}"
REGION="${4:?region}"
PUSH="${5:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CA_BUNDLE="${DW_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"
IMAGE="${REPO_URL}:${TAG}"
REGISTRY="${REPO_URL%%/*}"

command -v docker >/dev/null || { echo "ERROR: docker is required" >&2; exit 1; }
docker buildx version >/dev/null 2>&1 || { echo "ERROR: docker buildx plugin is required" >&2; exit 1; }

PIP_ARGS=()
SECRET_ARGS=(--network "${DW_BUILD_NETWORK:-host}")
if [[ -s "$CA_BUNDLE" ]]; then
  # The aws CLI (ECR login / manifest check) also needs the bundle behind WARP.
  export AWS_CA_BUNDLE="${AWS_CA_BUNDLE:-$CA_BUNDLE}"
  PIP_ARGS+=(--cert "$CA_BUNDLE")
  SECRET_ARGS+=(--secret "id=cacert,src=$CA_BUNDLE")
fi

case "$KIND" in
  agent)
    CONTEXT="$ROOT/agent"
    PLATFORM="linux/arm64"
    PY="$(command -v python3)"
    rm -rf "$CONTEXT/build/deps"
    mkdir -p "$CONTEXT/build/deps"
    "$PY" -m pip install --quiet --disable-pip-version-check ${PIP_ARGS[@]+"${PIP_ARGS[@]}"} \
      --target "$CONTEXT/build/deps" \
      --platform manylinux2014_aarch64 --implementation cp --python-version 3.12 \
      --only-binary=:all: --upgrade -r "$CONTEXT/requirements.txt"
    ;;
  embedding)
    CONTEXT="$ROOT/embedding"
    PLATFORM="linux/amd64"
    ;;
  *) echo "unknown kind $KIND" >&2; exit 2 ;;
esac

if [[ "$PUSH" == "--no-push" ]]; then
  echo ">> building $IMAGE ($PLATFORM) locally (not pushed)"
  docker buildx build --platform "$PLATFORM" --provenance=false --sbom=false \
    ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} --load -t "$IMAGE" "$CONTEXT"
  exit 0
fi

echo ">> logging in to $REGISTRY"
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRY" >/dev/null

echo ">> building and pushing $IMAGE ($PLATFORM)"
# type=registry pushes straight from BuildKit; oci-mediatypes=false + no provenance/SBOM gives a
# single Docker v2 manifest (no image index), which Lambda and AgentCore accept.
docker buildx build --platform "$PLATFORM" --provenance=false --sbom=false \
  ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} \
  --output "type=registry,name=$IMAGE,oci-mediatypes=false" "$CONTEXT"

# Lambda and AgentCore need a single-platform image manifest (not an index with attestations).
MT="$(aws ecr batch-get-image --region "$REGION" --repository-name "${REPO_URL#*/}" \
      --image-ids imageTag="$TAG" --query 'images[0].imageManifestMediaType' --output text)"
echo ">> pushed $IMAGE (manifest: $MT)"
case "$MT" in
  *manifest.list*|*image.index*) echo "ERROR: pushed an image index; Lambda/AgentCore need a single manifest" >&2; exit 1 ;;
esac

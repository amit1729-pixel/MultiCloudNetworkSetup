#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOCK_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "=================================================="
echo " Tearing Down Mock Multi-Cloud Environment"
echo "=================================================="

# 1. Delete Kind Kubernetes Cluster
CLUSTER_NAME="provider-a-k8s"
if kind get clusters 2>/dev/null | grep -q "^${CLUSTER_NAME}\$"; then
  echo "Deleting Kind cluster '${CLUSTER_NAME}'..."
  kind delete cluster --name "${CLUSTER_NAME}"
fi

# 2. Stop and remove Docker Compose containers and networks
echo "Stopping and removing Docker containers, networks, and volumes..."
cd "${MOCK_DIR}"
docker compose down -v --remove-orphans

echo "=================================================="
echo " Teardown Complete! Environment is clean."
echo "=================================================="

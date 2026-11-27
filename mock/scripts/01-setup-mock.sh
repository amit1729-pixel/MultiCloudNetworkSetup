#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOCK_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "=================================================="
echo " 1. Setting Up Mock Multi-Cloud Network Environment"
echo "=================================================="

# 1. Build and bring up Docker networks and containers
echo "[Step 1/5] Launching Docker Compose networks and containers..."
cd "${MOCK_DIR}"
docker compose down -v --remove-orphans >/dev/null 2>&1 || true
docker compose up -d --build

# 2. Setup Kind Kubernetes Cluster (representing Provider A Core Services)
echo "[Step 2/5] Initializing Provider A Kubernetes Cluster..."
CLUSTER_NAME="provider-a-k8s"
if kind get clusters 2>/dev/null | grep -q "^${CLUSTER_NAME}\$"; then
  echo "  Kind cluster '${CLUSTER_NAME}' already exists."
else
  echo "  Creating Kind cluster '${CLUSTER_NAME}' (single-zone 10-node representation)..."
  kind create cluster --config "${MOCK_DIR}/kind-cluster-config.yaml" --wait 2m
fi

# 3. Deploy Sample Microservice to Kubernetes
echo "[Step 3/5] Deploying sample core service to Kubernetes..."
kubectl apply -f "${MOCK_DIR}/k8s/sample-service.yaml"
kubectl rollout status deployment/sample-service --timeout=60s
kubectl rollout status deployment/internal-only-service --timeout=60s

# 4. Attach Kind Control-Plane to Provider A's VPC Network
echo "[Step 4/5] Attaching K8s control plane node to 'provider-a-vpc' (10.100.0.20)..."
KIND_CONTAINER="${CLUSTER_NAME}-control-plane"
# Disconnect first if already attached
docker network disconnect provider-a-vpc "${KIND_CONTAINER}" 2>/dev/null || true
docker network connect provider-a-vpc "${KIND_CONTAINER}" --ip 10.100.0.20

# 5. Configure Routing on Bare-Metal Workload Container
echo "[Step 5/5] Configuring route on bare-metal workload via Gateway B (10.200.0.254)..."
BM_IF=$(docker exec baremetal-workload ip -4 -o addr show | grep '10.200.0.' | awk '{print $2}' | head -n1)
docker exec baremetal-workload ip route replace 10.100.0.0/24 via 10.200.0.254 dev "${BM_IF:-eth0}"

echo "=================================================="
echo " Mock Environment Setup Complete!"
echo "=================================================="
echo "Topology Overview:"
echo "  - Provider A VPC Network: 10.100.0.0/24"
echo "    * Redis SaaS Endpoint:  10.100.0.10:6379"
echo "    * K8s Sample Service:   10.100.0.20:30080"
echo "    * WireGuard Gateway A:  10.100.0.254 (VPC) / 198.51.100.10 (WAN)"
echo ""
echo "  - Public Internet (WAN):  198.51.100.0/24"
echo ""
echo "  - Provider B Bare-Metal:  10.200.0.0/24"
echo "    * Bare-Metal Workload:  10.200.0.100"
echo "    * WireGuard Gateway B:  10.200.0.254 (LAN) / 198.51.100.20 (WAN)"
echo "=================================================="
echo "Run '${SCRIPT_DIR}/02-verify.sh' to test end-to-end connectivity."

#!/usr/bin/env bash
set -euo pipefail

echo "=================================================="
echo " Running Automated Verification Tests"
echo " Multi-Cloud Secure Private Network"
echo "=================================================="

PASS_COUNT=0
FAIL_COUNT=0

assert_success() {
  local test_name="$1"
  local cmd="$2"
  echo -n "  Testing: ${test_name} ... "
  if eval "${cmd}" >/dev/null 2>&1; then
    echo "[PASS]"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    echo "[FAIL]"
    echo "    Command failed: ${cmd}"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

echo ""
echo "--- Test Suite 1: WireGuard Tunnel Health ---"

# Check Gateway A WireGuard interface
assert_success "Gateway A WireGuard interface wg0 is UP" \
  "docker exec gateway-a wg show wg0 | grep -q 'interface: wg0'"

# Check Gateway B WireGuard interface
assert_success "Gateway B WireGuard interface wg0 is UP" \
  "docker exec gateway-b wg show wg0 | grep -q 'interface: wg0'"

# Check Handshake between Gateway B and Gateway A
assert_success "WireGuard handshake established between Gateway B and A" \
  "docker exec gateway-b wg show wg0 latest-handshakes | awk '{if (\$2 > 0) exit 0; else exit 1}'"

echo ""
echo "--- Test Suite 2: SaaS Access (Redis over Private Network) ---"

# Ping Redis from Bare-Metal Workload Container
assert_success "Bare-Metal workload reaches Redis SaaS (10.100.0.10) over VPN" \
  "docker exec baremetal-workload redis-cli -h 10.100.0.10 -p 6379 ping | grep -q 'PONG'"

# Write data to Redis from Bare-Metal Workload Container
assert_success "Bare-Metal workload writes key to Redis" \
  "docker exec baremetal-workload redis-cli -h 10.100.0.10 -p 6379 SET multi-cloud:status 'verified-secure' | grep -q 'OK'"

# Read data back from Redis
assert_success "Bare-Metal workload reads key back from Redis" \
  "docker exec baremetal-workload redis-cli -h 10.100.0.10 -p 6379 GET multi-cloud:status | grep -q 'verified-secure'"

echo ""
echo "--- Test Suite 3: Kubernetes Core Services Access ---"

# Query K8s Sample Service (NodePort 30080 on control-plane)
assert_success "Bare-Metal workload reaches selected K8s service (10.100.0.20:30080)" \
  "docker exec baremetal-workload curl -s -m 5 http://10.100.0.20:30080/ | grep -q 'sample-k8s-service'"

# Verify K8s workload itself reaches Redis over VPC
assert_success "K8s cluster node reaches Redis SaaS (10.100.0.10:6379) directly over VPC" \
  "docker exec provider-a-k8s-control-plane bash -c 'timeout 2 bash -c \"cat < /dev/null > /dev/tcp/10.100.0.10/6379\"'"

# Verify HTTP payload integrity
echo -n "  Sample Service Response: "
docker exec baremetal-workload curl -s http://10.100.0.20:30080/ | jq -c . || true

echo ""
echo "--- Test Suite 4: Network Isolation & Least-Privilege Verification ---"

# Verify Redis port 6379 is NOT exposed on host localhost
assert_success "Redis is NOT exposed on host localhost:6379" \
  "! nc -z -w 1 127.0.0.1 6379"

# Verify Bare-Metal cannot reach VPC directly without VPN gateway route
assert_success "Un-tunneled container on baremetal-net CANNOT reach Redis VPC (10.100.0.10:6379)" \
  "! docker run --rm --network baremetal-net alpine:3.21 sh -c 'nc -z -w 2 10.100.0.10 6379'"

# Verify Bare-Metal cannot reach unselected K8s service (30081)
assert_success "Bare-Metal is BLOCKED from unselected K8s service (10.100.0.20:30081)" \
  "! docker exec baremetal-workload curl -s -m 2 http://10.100.0.20:30081/"

# Verify Bare-Metal cannot reach K8s API server (6443)
assert_success "Bare-Metal is BLOCKED from K8s API server (10.100.0.20:6443)" \
  "! docker exec baremetal-workload nc -z -w 2 10.100.0.20 6443"

# Verify Bare-Metal routing enforces destination CIDR (10.100.0.0/24)
assert_success "Bare-Metal routing enforces destination CIDR (10.100.0.0/24)" \
  "docker exec baremetal-workload ip route | grep -q '10.100.0.0/24 via 10.200.0.254'"

echo ""
echo "--- Test Suite 5: Performance & Path Characteristics ---"

# RTT Latency check
echo "  Ping RTT from Bare-Metal to Redis SaaS (10.100.0.10):"
docker exec baremetal-workload ping -c 3 10.100.0.10 | tail -n 2

# WireGuard Transfer Stats
echo "  WireGuard Gateway B Transfer Statistics:"
docker exec gateway-b wg show wg0 transfer

echo ""
echo "=================================================="
echo " Test Summary: ${PASS_COUNT} Passed, ${FAIL_COUNT} Failed"
echo "=================================================="

if [ $FAIL_COUNT -eq 0 ]; then
  echo "ALL VERIFICATION CHECKS PASSED SUCCESSFULLY!"
  exit 0
else
  echo "SOME CHECKS FAILED. Check logs above."
  exit 1
fi

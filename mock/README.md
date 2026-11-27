# Mock Environment: Multi-Cloud Secure Private Network

This directory contains the reproducible local mock environment for the **Multi-Cloud Private Network Challenge**.

---

## 1. Mock Architecture & Component Mapping

| Challenge Requirement | Mock Implementation | Network / IP Address | Isolation / Accessibility |
| :--- | :--- | :--- | :--- |
| **Provider A Kubernetes Cluster** (10-node single-zone core platform) | `kind` cluster (`provider-a-k8s`) | `10.100.0.20` on `provider-a-vpc` | Hosts `sample-service` exposed via NodePort 30080 |
| **Provider A Managed SaaS Service** (e.g., Redis / RDS / SQS) | `redis:7-alpine` (`redis-saas`) | `10.100.0.10:6379` on `provider-a-vpc` | **Strictly private**: NO host port forwarding, NO access from WAN or bare-metal LAN |
| **Public Internet (WAN)** (untrusted transit) | Docker bridge network `wan-net` | `198.51.100.0/24` | Carries only encrypted WireGuard UDP:51820 datagrams |
| **Provider B Bare-Metal Workloads** (30 dedicated servers) | `baremetal-workload` container | `10.200.0.100` on `baremetal-net` | **Completely separate network**: No route or connection to `provider-a-vpc` |
| **Provider A WireGuard Gateway** | `gateway-a` | `10.100.0.254` (VPC) & `198.51.100.10` (WAN) | Terminates WireGuard, enables IP forwarding, SNAT/masquerade to VPC |
| **Provider B WireGuard Gateway** | `gateway-b` | `10.200.0.254` (LAN) & `198.51.100.20` (WAN) | Connects to Gateway A over WAN, routes `10.100.0.0/24` into tunnel |

---

## 2. Directory Structure

```
mock/
├── docker-compose.yml          # Defines isolated networks (VPC, WAN, Baremetal) & gateway/SaaS containers
├── kind-cluster-config.yaml    # Kind cluster configuration for Provider A K8s
├── k8s/
│   └── sample-service.yaml     # Kubernetes deployment and NodePort service for core API
├── gateway-a/                  # Provider A WireGuard Gateway (Dockerfile + entrypoint.sh)
├── gateway-b/                  # Provider B WireGuard Gateway (Dockerfile + entrypoint.sh)
├── baremetal/                  # Bare-metal test workload container (curl, redis-cli, tools)
└── scripts/
    ├── 00-prereqs.sh           # Validates required tools (docker, kind, kubectl)
    ├── 01-setup-mock.sh        # Automated 1-click bootstrap of the complete mock environment
    ├── 02-verify.sh            # Automated verification test suite
    └── 03-teardown.sh          # Clean teardown of all containers, networks, and kind cluster
```

---

## 3. Quickstart: Running the Mock

### Step 1: Verify Prerequisites
```bash
./scripts/00-prereqs.sh
```

### Step 2: Bootstrap the Entire Environment
```bash
./scripts/01-setup-mock.sh
```
*This command will:*
1. Start the Docker networks (`provider-a-vpc`, `wan-net`, `baremetal-net`).
2. Launch `redis-saas`, `gateway-a`, `gateway-b`, and `baremetal-workload`.
3. Spin up the `provider-a-k8s` Kind cluster.
4. Deploy the sample Kubernetes service (`sample-service`) on NodePort 30080.
5. Attach the Kind node to `provider-a-vpc` (`10.100.0.20`).
6. Configure the route table on the bare-metal container to direct `10.100.0.0/24` through `gateway-b`.

### Step 3: Run the Automated Verification Suite
```bash
./scripts/02-verify.sh
```
*Verification checks:*
- WireGuard handshakes and tunnel health on both gateways.
- Redis reachability and read/write operations from `baremetal-workload`.
- K8s sample service query (`HTTP 200 OK`) and JSON payload validation from `baremetal-workload`.
- Isolation verification (confirming Redis is NOT accessible from host localhost).
- Path MTU and RTT latency checks.

### Step 4: Teardown
```bash
./scripts/03-teardown.sh
```
Destroys the Kind cluster and cleans up all Docker containers, networks, and volumes.

# Multi-Cloud Secure Private Network Architecture

[![Architecture: WireGuard Kernel Overlay](https://img.shields.io/badge/Architecture-WireGuard%20Kernel%20Overlay-blue.svg)](#)
[![Kubernetes: Kind 1.33](https://img.shields.io/badge/Kubernetes-Kind%201.33-326ce5.svg)](#)
[![Team: 3 SREs](https://img.shields.io/badge/Operated%20by-3%20SREs-green.svg)](#)
[![Status: Production Blueprint & Verified Mock](https://img.shields.io/badge/Status-Verified-brightgreen.svg)](#)

A production-grade, operationally lightweight architecture and reproducible mock environment solving secure cross-cloud private networking between **30 bare-metal servers (Provider B)** and a **single-zone Kubernetes cluster with managed SaaS services (Provider A)** over the public internet.

---

## 1. Challenge & Context Overview

- **Provider A**: Hosts core platform services in a single-zone 10-node Kubernetes cluster and managed cloud SaaS services (managed Redis, databases, queues). SaaS services are reachable **only** via Provider A’s private VPC network.
- **Provider B**: Hosts main compute workloads across 30 bare-metal servers with standard public internet connectivity.
- **Constraints**:
  - **Single-zone**: The K8s cluster stays single-zone.
  - **No provider-level interconnect**: No direct fiber, cloud interconnect, or VPC peering exists or will be provisioned.
  - **Small team constraint**: Designed and operated by a **team of 3 SREs** alongside their regular engineering duties.
  - **Simplicity rule**: Unneeded complexity counts against the design.

---

## 2. High-Level Architecture

```
+----------------------------------------------------------------------------------------------------+
|                                    PROVIDER B: 30 Bare-Metal Hosts                                 |
|                                                                                                    |
|    +-----------------------------+     +-----------------------------+                             |
|    | Bare Metal Node #1..#30     |     | WireGuard Gateway B         |                             |
|    |   - Application Workload    |---->|   - wg0: 10.0.0.2           |                             |
|    |   - Route: 10.100.0.0/24    |     |   - WAN IP: 198.51.100.20   |                             |
|    +-----------------------------+     +--------------+--------------+                             |
+-------------------------------------------------------|--------------------------------------------+
                                                        |
                                          PUBLIC INTERNET (WAN Transit)
                                          WireGuard UDP:51820 (Encrypted)
                                                        |
+-------------------------------------------------------|--------------------------------------------+
|                                                       v                                            |
|                                        +------------------------------+                            |
|                                        | WireGuard Gateway A (HA Pair)|                            |
|                                        |   - WAN IP: 198.51.100.10    |                            |
|                                        |   - VPC IP: 10.100.0.254     |                            |
|                                        |   - wg0:    10.0.0.1         |                            |
|                                        |   - SNAT / Masquerade        |                            |
|                                        +--------------+---------------+                            |
|                                                       |                                            |
|                                        Provider A VPC (10.100.0.0/24)                              |
|                                                       |                                            |
|                        +------------------------------+------------------------------+             |
|                        |                                                             |             |
|                        v                                                             v             |
|    +--------------------------------------+                 +---------------------------------+    |
|    | Managed Cloud SaaS (Private Endpoints)|                 | Single-Zone Kubernetes Cluster  |    |
|    |   - Redis Cluster: 10.100.0.10:6379  |                 |   - Core Microservices (K8s)    |    |
|    |   - Managed DBs & Queues             |                 |   - NodePort / Ingress: 30080   |    |
|    +--------------------------------------+                 +---------------------------------+    |
|                                                                                                    |
|                                      PROVIDER A: Cloud VPC Subnet                                  |
+----------------------------------------------------------------------------------------------------+
```

---

## 3. Key Design Decisions & Why WireGuard Wins

### Comparison of Evaluated Architectures

| Solution | Operational Overhead (3 SREs) | Throughput & Latency | NAT & SaaS Traversal | Self-Healing / Roaming | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Kernel WireGuard (Selected)** | **Lowest**: ~4,000 LOC, in-kernel since Linux 5.6, no daemons to crash, zero crypto renegotiation loops. | **Line-rate**: ChaCha20-Poly1305, zero-copy kernel networking. | Seamless via Gateway SNAT into VPC CIDR. | **Instantaneous**: UDP connectionless state, silent roaming. | **WINNER** |
| **Legacy IPsec (IKEv2 / StrongSwan)** | **High**: Phase 1/2 negotiation states, complex DPD timers, certificate management. | Moderate: Higher CPU context-switching overhead. | Requires complex NAT-Traversal (NAT-T) and phase 2 selectors. | Poor: Frequent half-dead tunnels during transient packet loss. | Rejected |
| **Mesh Overlay (Cilium / Tailscale)** | Low-Medium: Third-party control-plane dependency (Tailscale) or BGP mesh complexity (Cilium). | Good, but unnecessary $N(N-1)/2$ full mesh overhead for asymmetric traffic. | Requires subnet router routing tables. | High, but adds third-party vendor risk. | Rejected |
| **L4/L7 Ingress Proxies (mTLS Envoy)** | High: Must configure and maintain TLS termination, SNI routing, and proxy listeners per service port. | High latency overhead: L7 proxy buffers and double TLS termination. | Fails for arbitrary binary protocols or dynamic SaaS endpoints. | Dependent on ingress load balancers. | Rejected |

### Why This Architecture Fits the 3-Person SRE Team
1. **Zero-Maintenance Datapath**: WireGuard is built directly into the modern Linux kernel (`ip link add dev wg0 type wireguard`). There are no userspace daemons that can deadlock or crash under memory pressure.
2. **Transparent SNAT (Masquerade)**: Managed cloud SaaS (like AWS ElastiCache/RDS or GCP Cloud SQL) only accept connections from IP addresses within their VPC CIDR. By applying iptables masquerade on Gateway A, bare-metal traffic arrives at Redis with source IP `10.100.0.254`, requiring zero routing changes to managed SaaS.
3. **No MTU Blackholes**: By configuring MTU 1420 and enforcing TCP MSS Clamping (`iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu`), packet drops due to Path MTU Discovery (PMTUD) failure are completely eliminated.

---

## 4. Repository Structure

```
.
├── README.md                       # Complete solution walkthrough & quickstart
├── docs/
│   ├── 01-design-notes.md          # Deliverable 1: Design notes (assumptions, choices, risks, rollout)
│   ├── 02-production-plan.md       # Deliverable 3: Production plan (P0-P2 backlog, non-goals, triggers)
│   ├── architecture-diagrams.md    # Visual Mermaid diagrams (L3 topology, sequence diagram)
│   └── network-diagram.html        # Interactive HTML network topology & packet flow visualizer
└── mock/
    ├── README.md                   # Mock environment documentation
    ├── docker-compose.yml          # Isolated Docker networks (VPC, WAN, Baremetal)
    ├── kind-cluster-config.yaml    # Kubernetes cluster definition (single-zone representation)
    ├── k8s/
    │   └── sample-service.yaml     # Kubernetes deployment and NodePort service
    ├── gateway-a/                  # Provider A WireGuard Gateway (Dockerfile + entrypoint.sh)
    ├── gateway-b/                  # Provider B WireGuard Gateway (Dockerfile + entrypoint.sh)
    ├── baremetal/                  # Bare-metal test workload container
    └── scripts/
        ├── 00-prereqs.sh           # Verifies dependencies (docker, kind, kubectl)
        ├── 01-setup-mock.sh        # 1-click bootstrap of mock environment
        ├── 02-verify.sh            # Automated verification test suite
        └── 03-teardown.sh          # Clean teardown script
```

---

## 5. Quickstart: Reproducing the Mock Environment

### Prerequisites
- Docker Desktop (or Linux Docker engine)
- `kind` CLI (`brew install kind`)
- `kubectl` CLI (`brew install kubernetes-cli`)

### 1. Verify Prerequisites
```bash
./mock/scripts/00-prereqs.sh
```

### 2. Bootstrap the Complete Mock
```bash
./mock/scripts/01-setup-mock.sh
```
This builds the Docker networks, boots `redis-saas` (isolated to `provider-a-vpc`), launches both WireGuard gateways, provisions the `provider-a-k8s` cluster, deploys the sample service, and configures routing.

### 3. Run Automated End-to-End Verification
```bash
./mock/scripts/02-verify.sh
```

**Expected Output:**
```text
==================================================
 Running Automated Verification Tests
 Multi-Cloud Secure Private Network
==================================================

--- Test Suite 1: WireGuard Tunnel Health ---
  Testing: Gateway A WireGuard interface wg0 is UP ... [PASS]
  Testing: Gateway B WireGuard interface wg0 is UP ... [PASS]
  Testing: WireGuard handshake established between Gateway B and A ... [PASS]

--- Test Suite 2: SaaS Access (Redis over Private Network) ---
  Testing: Bare-Metal workload reaches Redis SaaS (10.100.0.10) over VPN ... [PASS]
  Testing: Bare-Metal workload writes key to Redis ... [PASS]
  Testing: Bare-Metal workload reads key back from Redis ... [PASS]

--- Test Suite 3: Kubernetes Core Services Access ---
  Testing: Bare-Metal workload reaches selected K8s service (10.100.0.20:30080) ... [PASS]
  Testing: K8s cluster node reaches Redis SaaS (10.100.0.10:6379) directly over VPC ... [PASS]
  Sample Service Response: {"status":"ok","service":"sample-k8s-service","provider":"Provider A","zone":"single-zone-1a","team":"sre-core","timestamp":"2026-11-24"}

--- Test Suite 4: Network Isolation & Least-Privilege Verification ---
  Testing: Redis is NOT exposed on host localhost:6379 ... [PASS]
  Testing: Un-tunneled container on baremetal-net CANNOT reach Redis VPC (10.100.0.10:6379) ... [PASS]
  Testing: Bare-Metal is BLOCKED from unselected K8s service (10.100.0.20:30081) ... [PASS]
  Testing: Bare-Metal is BLOCKED from K8s API server (10.100.0.20:6443) ... [PASS]
  Testing: Bare-Metal routing enforces destination CIDR (10.100.0.0/24) ... [PASS]

--- Test Suite 5: Performance & Path Characteristics ---
  Ping RTT from Bare-Metal to Redis SaaS (10.100.0.10):
3 packets transmitted, 3 packets received, 0% packet loss
round-trip min/avg/max = 0.216/0.314/0.493 ms
  WireGuard Gateway B Transfer Statistics:
T9v6lO7pKl8WZYTW00E6rDHDSC+4PogyoIUZdD0elDo=	3372	4276

==================================================
 Test Summary: 13 Passed, 0 Failed
==================================================
ALL VERIFICATION CHECKS PASSED SUCCESSFULLY!
```

### 4. Teardown
```bash
./mock/scripts/03-teardown.sh
```

---

## 6. Interview Talking Points & Discussion Guide

During the 90-minute technical session, be prepared to discuss:

1. **How do you handle Gateway A failure?**
   - In production, deploy an Active/Active HA pair behind a Cloud Network Load Balancer (NLB) with health checks probing UDP port 51820 or an HTTP health check daemon. If one gateway node fails, the NLB shifts traffic in < 3 seconds.
2. **What if we scale from 30 bare-metal nodes to 300?**
   - Single WireGuard gateway can comfortably handle 500+ peers and 3–5 Gbps line rate.
   - For 300 nodes, transition key management from static inventory to lightweight automated coordination (e.g. HashiCorp Vault / KMS + Ansible or Headscale).
   - If egress bandwidth exceeds a single gateway's NIC limit (e.g. 10 Gbps), deploy multiple gateway nodes with equal-cost multi-path (ECMP) or DNS round-robin endpoints.
3. **What about DNS resolution for private cloud endpoints?**
   - Deploy split-horizon DNS: Bare-metal nodes resolve `*.provider-a.internal` by querying Provider A CoreDNS via `10.0.0.1:53` across the tunnel, while resolving all public internet queries via local datacenter resolvers.
4. **How do we contain blast radius?**
   - Least privilege firewalling (`nftables` on gateway, Cloud Security Groups in Provider A): bare-metal IPs are restricted to explicit destination ports (Redis 6379, Postgres 5432, K8s Ingress 443). All other ports and VPC subnets are dropped.

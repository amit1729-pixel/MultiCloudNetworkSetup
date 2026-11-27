# Multi-Cloud Private Network: Production Plan & Deliberate Non-Goals

> **Deliverable 3**: Comprehensive roadmap covering everything the mock environment omits, structured as a prioritized to-do list, along with architectural trade-offs, deliberate omissions, and triggers for revisiting them.

---

## 1. Prioritized Production To-Do List

This backlog is prioritized specifically through the lens of a **3-person SRE team** balancing reliability, security, and low maintenance toil.

### Priority P0: Critical for Production Launch (Must Have Before Traffic Cutover)

| Item | Component | Description & Rationale | Acceptance Criteria |
| :--- | :--- | :--- | :--- |
| **P0.1** | **VPC Gateway High Availability (HA)** | In the mock, a single gateway container represents Provider A. In production, deploy an **Active/Active or Active/Passive HA pair** in Provider A across two gateway instances behind a Cloud Network Load Balancer (NLB) or DNS failover. A single gateway node is an unacceptable single point of failure. | Gateway failover test completes within 5 seconds with zero dropped TCP connections (retransmitted automatically). |
| **P0.2** | **Terraform IaC & Cloud-Init** | Codify all Provider A infrastructure: VPC subnets, Security Groups, route tables, and gateway instances. Gateway OS configuration (IP forwarding, sysctl, WireGuard installation) fully driven by Cloud-Init. | Clean `terraform apply` reproduces an identical, production-ready gateway infrastructure from scratch. |
| **P0.3** | **Ansible Automation for Bare-Metal** | Automate deployment and configuration of WireGuard across all 30 bare-metal nodes. Nodes generate cryptographic keypairs locally; public keys are collected and registered to gateway configuration via Ansible inventory. | Running `ansible-playbook -i hosts deploy-vpn.yml` configures all 30 nodes in under 2 minutes. |
| **P0.4** | **Least-Privilege Firewalling (nftables/SG)** | In the mock, routing allows generic access. In production, enforce strict firewall rules on both the Provider A Security Group and the gateway Linux firewall (`nftables`): only allow bare-metal IPs to connect to designated SaaS ports (e.g. Redis 6379, Postgres 5432, K8s Ingress 443). Drop all other cross-cloud traffic. | Scans from bare metal to unauthorized ports in Provider A VPC are immediately dropped. |
| **P0.5** | **TCP MSS Clamping & MTU Hardening** | Enforce `--clamp-mss-to-pmtu` on the WireGuard gateway and set interface MTU to 1420. Without MSS clamping, large packets exceeding WAN MTU (due to WireGuard 60-byte encapsulation overhead) get silently dropped by routers that don't send ICMP fragmentation-needed packets. | Tests with full 1500-byte MTU TCP payloads (e.g., large DB bulk dumps, `iperf3 -l 64k`) pass without hanging or packet drops. |
| **P0.6** | **Prometheus Monitoring & Core Alerts** | Deploy `prometheus-wireguard-exporter` and `node_exporter` on gateways. Configure Prometheus alerts: tunnel handshake freshness (`time() - wg_last_handshake_seconds > 180`), high packet loss, CPU/memory saturation, and gateway bandwidth saturation (> 80%). | Alerts fire in test sandbox when WireGuard interface is stopped or packet loss is simulated. |

---

### Priority P1: Operational Hardening & Automation (First 30 Days Post-Launch)

| Item | Component | Description & Rationale | Acceptance Criteria |
| :--- | :--- | :--- | :--- |
| **P1.1** | **Automated Cryptographic Key Rotation** | WireGuard keys should be rotated periodically (e.g. every 90 days) or immediately upon host decommissioning. Store keys securely using HashiCorp Vault, AWS Secrets Manager, or Google Cloud Secret Manager. | Automated CI/CD workflow rotates public/private keypairs with zero downtime during off-peak hours. |
| **P1.2** | **Split-Horizon Internal DNS Forwarding** | Bare-metal workloads must resolve Provider A private cloud DNS records (e.g. `*.database.provider-a.internal`) seamlessly. Configure `systemd-resolved` or local `dnsmasq` on bare-metal hosts to forward queries for Provider A internal domains across the VPN to Provider A's CoreDNS / Cloud DNS. | `dig db.internal.provider-a.net` resolves to `10.100.x.x` from bare metal without disrupting public internet DNS resolution. |
| **P1.3** | **Automated Gateway OS Patching & Rolling Reboots** | Linux kernel updates and security patches must be applied continuously. With a 3-person SRE team, manual patching invites neglect. Automate rolling updates via a blue/green or canary gateway replacement pipeline. | Single gateway can be terminated or rebooted; traffic reroutes to peer gateway automatically with zero human intervention. |
| **P1.4** | **Synthetic End-to-End Blackbox Probing** | Deploy Prometheus Blackbox Exporter or Datadog synthetic checks from Provider B bare-metal servers probing Redis `PING`, Postgres `SELECT 1`, and K8s health endpoints over the VPN tunnel every 15 seconds. | Latency, jitter, and availability dashboards available in Grafana; instant alerting on degradation. |

---

### Priority P2: Scale, Optimization & Day-2 Polish (Next 60–90 Days)

| Item | Component | Description & Rationale | Acceptance Criteria |
| :--- | :--- | :--- | :--- |
| **P2.1** | **Dynamic BGP Routing (FRRouting)** | If bare-metal fleet grows or subnets expand, migrate from static routes to dynamic eBGP over WireGuard using FRRouting (FRR). Propagates newly added VPC subnets or K8s CIDRs dynamically to bare metal. | Adding a new subnet in Provider A VPC is learned by bare-metal routing tables within 3 seconds. |
| **P2.2** | **Kernel Performance Tuning (sysctl & BPF)** | Optimize Linux network stack on gateways: tune `net.core.rmem_max`, `net.core.wmem_max`, `net.ipv4.tcp_congestion_control = bbr`, and enable multi-queue network cards (RSS) bound to WireGuard CPU affinities. | Gateway achieves 10+ Gbps throughput with < 10% CPU usage per core. |
| **P2.3** | **Disaster Recovery & Redundant WAN Paths** | In bare-metal environments, configure dual WAN uplinks (ISP multihoming) with automatic failover if the primary transit provider experiences degraded performance or BGP leaks. | Simulated WAN interface down on bare metal shifts WireGuard UDP traffic to secondary WAN in < 2 seconds. |

---

## 2. Deliberate Non-Goals (What We Chose NOT to Build)

For a 3-person SRE team, deciding what **not** to build is just as critical as the architecture itself. Unneeded complexity is the single largest threat to team sustainability and platform availability.

### 1. Deliberately Omitted: Full Mesh Overlay (e.g., Full Mesh Cilium ClusterMesh, Tailscale Mesh between all 40 nodes)
- **Why we chose NOT to build it**:
  - The requirement is strictly asymmetric: 30 bare-metal servers need to access services in Provider A's VPC.
  - Bare-metal hosts do NOT need cross-host connectivity back into each other over this tunnel, and K8s pods do NOT need to initiate connections into bare-metal servers.
  - A full mesh topology across 40 nodes creates $N(N-1)/2 = 780$ peer connections, requiring continuous peer state synchronization, health checks, and connection keepalives.
- **What would make us revisit this decision**:
  - If workloads evolve to require bidirectional, arbitrary microservice-to-microservice communication (e.g. K8s pods needing to initiate direct RPC calls to individual bare-metal workloads), or if nodes need cross-cloud distributed storage replication (e.g. Ceph / CockroachDB spans).

### 2. Deliberately Omitted: Legacy Hardware-Emulated IPsec VPN (StrongSwan / Libreswan / BGP over IPsec)
- **Why we chose NOT to build it**:
  - IPsec is notorious for phase 1/2 cryptographic renegotiation failures, complex Dead Peer Detection (DPD) timeouts, fragile state synchronization, and high MTU overhead.
  - Debugging an IPsec tunnel failure requires deep protocol analyzer skills that place an unreasonable cognitive load on a 3-person SRE team.
  - WireGuard has no crypto negotiation, is built directly into the modern Linux kernel, and requires only public keys and IPs.
- **What would make us revisit this decision**:
  - If compliance mandates require FIPS-140-2 cryptographic certification (which legacy IPsec suites have certified modules for, while WireGuard's modern crypto suite ChaCha20-Poly1305 is awaiting formal FIPS certification in specific conservative enterprise frameworks).

### 3. Deliberately Omitted: Custom In-House Software-Defined Networking (SDN) Controller
- **Why we chose NOT to build it**:
  - Building a custom control plane to orchestrate routes, VXLAN tunnels, or OpenFlow switches creates severe technical debt and maintenance liabilities for a 3-engineer team.
- **What would make us revisit this decision**:
  - There is virtually no plausible business scenario where a 3-person team should build a proprietary SDN when standard Linux kernel routing and WireGuard solve 100% of the requirements.

### 4. Deliberately Omitted: Dedicated Direct Cloud Interconnect / AWS Direct Connect / GCP Interconnect
- **Why we chose NOT to build it**:
  - Explicitly ruled out by constraint 1.2: *"No provider-level private connectivity (peering, interconnect, transit) will be available between the providers."*
- **What would make us revisit this decision**:
  - If cross-cloud traffic volume exceeds 10 Gbps continuously, or cross-cloud packet transit latency over public internet becomes the primary bottleneck for business SLAs, justifying the multi-month lead time and substantial recurring cost of physical cross-connects (e.g. Equinix Cloud Exchange / Megaport).

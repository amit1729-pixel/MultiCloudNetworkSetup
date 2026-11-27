# Multi-Cloud Private Network: Architecture & Design Notes

> **Context**: SRE Systems Architecture Challenge  
> **Author**: SRE Team  
> **Status**: Proposed Architecture & Production Blueprint  
> **Scope**: Secure, scalable, automated connectivity from Provider B (30 Bare-Metal servers) to Provider A (Single-Zone K8s + Managed VPC SaaS Services) over Public Internet.

---

## 1. Executive Summary & Core Constraints

Our infrastructure spans two distinct operational footprints with **no provider-level private connectivity (no cloud interconnect, no direct fiber, no VPC peering)**:
- **Provider A**: Hosts core platform services in a single-zone 10-node Kubernetes cluster and managed VPC-only SaaS services (managed databases, message queues, caches).
- **Provider B**: Hosts high-compute bare-metal workloads on 30 dedicated servers with public internet access.
- **Team Constraint**: Built, secured, and operated by a **small SRE team of 3 engineers** alongside their existing day-to-day responsibilities.
- **Key Tenet**: Avoid unneeded complexity. Prefer standard, battle-tested, zero-maintenance primitives over heavy custom orchestrators.

---

## 2. Architectural Choices & Trade-off Matrix

When connecting 30 remote bare-metal hosts across the public internet into a cloud VPC, four principal architectures were evaluated:

| Criterion | Option 1: Legacy IPsec (IKEv2 / StrongSwan) | Option 2: Kernel WireGuard Hub-and-Spoke (Selected) | Option 3: Managed SaaS Overlay (Tailscale / ZeroTier) | Option 4: L4/L7 Ingress Proxies (mTLS Envoy/Traefik) |
| :--- | :--- | :--- | :--- | :--- |
| **Operational Overhead (3 SREs)** | **High**: Complex state machines, phase 1/2 crypto renegotiation, fragile DPD. | **Minimal**: Stateless, instant handshakes, in-kernel, ~4,000 lines of code. | **Lowest**: Managed control plane, but introduces 3rd-party SaaS dependency. | **Medium-High**: Requires managing ingress per protocol (TCP/HTTP) and SNI routing. |
| **Performance & Latency** | Moderate: Overhead from crypto negotiation, higher CPU consumption. | **High line-rate**: ChaCha20-Poly1305, zero-copy kernel networking. | High: WireGuard-based, but potential DERP relay latency fallback. | Adds L7 proxy hop, protocol-specific buffers. |
| **Support for Non-HTTP SaaS (Redis, DBs)** | Native L3/L4 IP routing. | **Native L3/L4 IP routing**. | Native L3/L4. | Requires custom L4 TCP SNI / TLS passthrough per port. |
| **Vendor Lock-in & Data Sovereignty** | Open standard (IETF). | **Open source, standard Linux kernel (v5.6+)**. | Proprietary control plane (unless self-hosting Headscale). | Open source (Envoy/NGINX). |
| **Reliability & Self-Healing** | Poor: Tunnels can get stuck in half-open state when UDP drops. | **Exceptional**: Silent roaming, handles endpoint IP changes and reboots transparently. | High, but external SaaS outage risk. | Dependent on ingress load balancers. |

### The Winning Architecture: WireGuard-Based Secure Overlay with Cloud VPC NAT Routing

We selected a **WireGuard-based Hub-and-Spoke / Point-to-Site Architecture**:
1. **Provider A (VPC Hub)**:
   - An HA pair of hardened Linux WireGuard Gateway instances located in Provider A's VPC (multi-instance with active/active or active/passive failover behind a Cloud Network Load Balancer / Elastic IP).
   - The gateway performs routing and IP masquerading (SNAT) into Provider A’s private VPC subnets.
2. **Provider B (Bare-Metal Spoke)**:
   - **Dual Strategy**:
     - *Primary (Recommended for 30 nodes)*: Host-level WireGuard agents deployed via Ansible / Cloud-Init directly on each of the 30 bare-metal servers. Each host establishes a point-to-point UDP cryptokey tunnel to Provider A's gateway. This eliminates single-point-of-failure (SPOF) and bottleneck routers at Provider B, provides per-host isolation, and scales horizontally with bare-metal compute.
     - *Alternative (Site-to-Site Gateway pair)*: An HA gateway pair at Provider B advertising the VPC subnet via local default gateway routing. (Modeled in our mock to illustrate site-to-site topology).

---

## 3. How It Fits Together (Topology & Traffic Flow)

```
+----------------------------------------------------------------------------------------------------+
|                                         PROVIDER B (Bare Metal)                                     |
|                                                                                                    |
|   +--------------------------+   +--------------------------+   +--------------------------+       |
|   |   Bare Metal Host #1     |   |   Bare Metal Host #2     |   |   Bare Metal Host #30    |       |
|   |  - Workload Container    |   |  - Workload Container    |   |  - Workload Container    |       |
|   |  - WireGuard Client (wg0)|   |  - WireGuard Client (wg0)|   |  - WireGuard Client (wg0)|       |
|   |    IP: 10.0.0.11/24      |   |    IP: 10.0.0.12/24      |   |    IP: 10.0.0.40/24      |       |
|   +------------+-------------+   +------------+-------------+   +------------+-------------+       |
|                |                              |                              |                     |
|                +------------------------------+------------------------------+                     |
|                                               |                                                    |
|                                   Encrypted WireGuard UDP:51820                                    |
+-----------------------------------------------|----------------------------------------------------+
                                                |
                                      PUBLIC INTERNET (WAN)
                                                |
+-----------------------------------------------|----------------------------------------------------+
|                                               v                                                    |
|                               +-------------------------------+                                    |
|                               |  Provider A Internet Gateway  |                                    |
|                               |  & Network Load Balancer (NLB)|                                    |
|                               +---------------+---------------+                                    |
|                                               |                                                    |
|                                       UDP:51820 Load Balancing                                     |
|                                               |                                                    |
|                   +---------------------------+---------------------------+                        |
|                   |                                                       |                        |
|                   v                                                       v                        |
|   +-------------------------------+                       +-------------------------------+        |
|   | WireGuard Gateway A1 (Active) |                       | WireGuard Gateway A2 (Active) |        |
|   |   - wg0: 10.0.0.1/24          |                       |   - wg0: 10.0.0.2/24          |        |
|   |   - eth0: 10.100.0.254/24     |                       |   - eth0: 10.100.0.253/24     |        |
|   |   - iptables MASQUERADE (SNAT)|                       |   - iptables MASQUERADE (SNAT)|        |
|   +---------------+---------------+                       +---------------+---------------+        |
|                   |                                                       |                        |
|                   +---------------------------+---------------------------+                        |
|                                               |                                                    |
|                                   Private VPC (10.100.0.0/16)                                      |
|                                               |                                                    |
|                +------------------------------+------------------------------+                     |
|                |                                                             |                     |
|                v                                                             v                     |
|   +------------------------------------+                    +----------------------------------+   |
|   | Managed Cloud SaaS (Private Endpts)|                    | Single-Zone Kubernetes Cluster   |   |
|   |  - Redis Cluster: 10.100.1.10:6379 |                    |  - 10 Worker Nodes (10.100.2.x)  |   |
|   |  - PostgreSQL:    10.100.1.20:5432 |                    |  - Internal Ingress / Services   |   |
|   |  - Cloud Queues:  10.100.1.30:443  |                    |    (e.g., sample-svc: 10.96.x.x) |   |
|   +------------------------------------+                    +----------------------------------+   |
|                                                                                                    |
|                                          PROVIDER A (VPC)                                          |
+----------------------------------------------------------------------------------------------------+
```

### End-to-End Packet Walkthrough

1. **Bare-metal initiates connection** to Provider A SaaS (e.g. `10.100.1.10:6379`):
   - Linux kernel routing table on bare-metal host matches `10.100.0.0/16 via dev wg0`.
   - WireGuard driver encapsulates TCP packet inside a UDP packet (source UDP port ephemeral, destination UDP 51820) encrypted with Gateway A's public key.
2. **Transit over Public Internet**:
   - Packet crosses the public internet as pure authenticated ciphertext (ChaCha20-Poly1305). No third party can decrypt, tamper with, or replay the packet.
3. **Ingress at Provider A**:
   - Arrives at WireGuard Gateway in Provider A.
   - WireGuard decrypts the payload, verifies cryptographic identity (`AllowedIPs = 10.0.0.11/32`), and emits the plain IP packet onto the internal stack.
4. **VPC Forwarding & SNAT (Masquerade)**:
   - Gateway A forwards the packet to `eth0` (VPC network).
   - An `iptables` rule applies SNAT (`MASQUERADE`): source IP becomes Gateway A's private VPC IP (`10.100.0.254`).
   - *Why SNAT?* Managed SaaS endpoints (like AWS RDS/ElastiCache or GCP Cloud SQL) only know how to route responses back to subnets within the VPC CIDR. SNAT guarantees that the SaaS service replies to Gateway A without requiring custom routing tables inside managed SaaS engines.
5. **Reaching Kubernetes Services**:
   - For Kubernetes services, bare-metal workloads can reach either:
     - The **Internal Ingress Controller** (NodePort or Internal Load Balancer IP in VPC subnet `10.100.2.x`), or
     - Direct **ClusterIP** (`10.96.0.0/12`) if Gateway A has route forwarding into the K8s Pod/Service CIDR.
6. **Return Path**:
   - The destination replies to Gateway A (`10.100.0.254`).
   - Gateway A's conntrack table reverses the NAT, re-encapsulates the response via WireGuard `wg0`, and sends the encrypted UDP reply back to the bare-metal server.

---

## 4. Key Assumptions

1. **IP Addressing & No Overlapping CIDRs**:
   - Provider A VPC: `10.100.0.0/16`
   - Provider A Kubernetes Service CIDR: `10.96.0.0/12`
   - Provider A Kubernetes Pod CIDR: `10.244.0.0/16`
   - WireGuard Overlay Network: `10.0.0.0/24`
   - Provider B Bare-Metal LAN: `10.200.0.0/16` (public IPs on external NICs, private LAN internally).
   - *Assumption*: No IP collisions exist between Provider A and Provider B subnets.
2. **Bandwidth & Traffic Characteristics**:
   - 30 bare-metal nodes generating operational database and queue calls.
   - Estimated aggregate cross-cloud throughput: 500 Mbps – 2 Gbps. (Well within standard modern single-core WireGuard throughput of 3–5 Gbps).
3. **Security Boundaries**:
   - Bare metal nodes are considered a semi-trusted zone: they are under our administrative control, but reside in an external provider. Access into Provider A should adhere to the **Principle of Least Privilege**:
     - Bare-metal hosts should ONLY reach specific ports (e.g. Redis 6379, Postgres 5432, K8s Ingress 443).
     - WireGuard Gateway enforces strict `iptables`/`nftables` packet filtering.
4. **DNS Resolution**:
   - Managed SaaS services often use private DNS zones (e.g., `*.redis.cache.provider-a.internal`).
   - Bare-metal nodes need split-horizon DNS: internal domains resolve via Provider A's CoreDNS / Cloud DNS (forwarded through the tunnel), while public queries resolve via local upstream DNS.
5. **MTU / MSS Clamping**:
   - Public internet MTU is standard 1500 bytes.
   - WireGuard overhead: IPv4 header (20 bytes) + UDP header (8 bytes) + WireGuard header (32 bytes) = 60 bytes total overhead (80 bytes on IPv6).
   - *Assumption & Configuration*: WireGuard MTU is set to **1420 bytes**, and TCP MSS clamping (`iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu`) is enforced on gateways to prevent MTU blackholes.

---

## 5. Risk Analysis & Mitigations

| Risk | Severity | Impact | Mitigation Strategy |
| :--- | :---: | :--- | :--- |
| **Provider A Single-Zone Constraint** | Medium | If Provider A's availability zone experiences a datacenter outage, both K8s and the WireGuard gateway go down. | The single-zone constraint is fixed by requirements. Mitigation: Gateway configuration and state are 100% ephemeral and codified in Terraform/Ansible; automated health checks alert immediately; disaster recovery runbook documents rapid failover. |
| **Gateway Bottleneck or Single Point of Failure (SPOF)** | High | Loss of gateway cuts all 30 bare-metal nodes from SaaS and K8s. | In production, deploy an **Active/Active HA Pair** behind an external Layer 4 Network Load Balancer (or BGP Equal-Cost Multi-Path / floating IP). WireGuard's stateless UDP design allows seamless traffic balancing across multiple gateway nodes. |
| **MTU / Packet Fragmentation Blackhole** | Medium | Large DB query payloads or bulk messages hang indefinitely due to PMTU discovery failures. | Implement strict **TCP MSS Clamping** on the WireGuard gateway (`--clamp-mss-to-pmtu`). Explicitly configure MTU 1420 on WireGuard interfaces. |
| **Key Compromise or Key Rotation Overhead** | Medium | Manual key management on 30+ servers becomes an operational burden for 3 SREs. | Automate key generation and distribution via HashiCorp Vault / KMS + Ansible or use an automated coordination engine (e.g. lightweight Headscale / Netbird / WireGuard key rotation cron). |
| **Asymmetric Routing** | Low | Packets entering via Gateway 1 and leaving via Gateway 2 could be dropped by stateful firewalls. | Enforce SNAT on the WireGuard gateway instances so return traffic is forced back to the originating gateway node. |
| **SRE Operational Burnout (3-person team)** | High | Complex networking setup causes constant out-of-hours pages. | Keep it simple: WireGuard has zero renegotiation timeouts, no BGP flap loops, and no complex daemon crashes. Comprehensive Prometheus monitoring and alerts on peer latency and handshake age (`wg_last_handshake_seconds_ago < 180`). |

---

## 6. Path to Production & Migration Strategy

How the SRE team takes this architecture from design to 24/7 production:

1. **Step 1: Infrastructure as Code (IaC)**
   - Provision VPC Gateways in Provider A using **Terraform** (VM instance template, cloud network interfaces, security groups allowing UDP 51820).
   - Configure gateway operating system using cloud-init / Ansible (enable IP forwarding, sysctl tuning, `nftables` rules).
2. **Step 2: Configuration Management & Automation on Bare-Metal**
   - Package the WireGuard client configuration as an **Ansible role** or **SaltStack state**.
   - Bare-metal hosts generate their private keys locally; public keys are registered to the gateway inventory.
   - Configure `systemd-networkd` or `wg-quick@wg0` for boot-time persistence and automatic reconnection.
3. **Step 3: Split-Horizon DNS Integration**
   - Deploy a lightweight DNS forwarding rule (via `systemd-resolved` or `dnsmasq`) on bare metal nodes: queries for `*.internal.provider-a.net` are forwarded over `10.0.0.1:53` to Provider A's CoreDNS.
4. **Step 4: Canary Rollout & Validation**
   - Enable tunnel on **1 non-critical bare-metal server**.
   - Verify latency, bandwidth (iperf3), MTU handling, and synthetic load against Redis and sample K8s services.
   - Incrementally roll out to 5, 10, then all 30 hosts.
5. **Step 5: Monitoring & Alerting**
   - Deploy `prometheus-wireguard-exporter` on gateways.
   - Alerting rules:
     - `WireGuardPeerStaleHandshake`: `time() - wg_last_handshake_seconds > 180` (triggers warning).
     - `WireGuardGatewayHighPacketLoss`: ping loss to bare metal endpoints > 5%.
     - `WireGuardThroughputSaturation`: network interface utilization > 80%.
6. **Step 6: Day-2 Operational Runbooks**
   - Runbook for adding a 31st bare-metal server (one-command Ansible execution).
   - Runbook for gateway node replacement / patching (drain NLB, update instance, re-enable).
   - Runbook for emergency key revocation.

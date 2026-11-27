# Multi-Cloud Private Network: Architecture & Topology Diagrams

This document contains formal visual diagrams illustrating the multi-cloud network topology, packet flows, security boundaries, and high-availability architecture.

> [!TIP]
> **Interactive Visualizer**: You can also open the self-contained interactive visualizer page at [docs/network-diagram.html](file:///Users/amitkumar/MultiCloudNetworkSetup/docs/network-diagram.html) in any browser to inspect topologies, step through packet flows, and review mock vs. production comparisons.

---

## 1. High-Level Multi-Cloud Network Topology

```mermaid
flowchart TB
    subgraph ProviderB["Provider B: On-Premise / Bare Metal (30 Nodes)"]
        direction TB
        BM1["Bare Metal 01\n(Workload + wg0)\n10.0.0.11"]
        BM2["Bare Metal 02\n(Workload + wg0)\n10.0.0.12"]
        BMn["Bare Metal 30\n(Workload + wg0)\n10.0.0.40"]
    end

    subgraph Internet["Public Internet (Encrypted WAN Transit)"]
        direction LR
        UDP["WireGuard Tunnels\nEncrypted UDP Port 51820\nChaCha20-Poly1305"]
    end

    subgraph ProviderA["Provider A: Cloud VPC (10.100.0.0/16)"]
        direction TB
        subgraph GatewayTier["VPC Gateway Tier"]
            NLB["Cloud Network Load Balancer\nPublic IP: 198.51.100.10\nUDP:51820"]
            GW1["WireGuard Gateway A1\nVPC IP: 10.100.0.254\nwg0: 10.0.0.1"]
            GW2["WireGuard Gateway A2\nVPC IP: 10.100.0.253\nwg0: 10.0.0.2"]
        end

        subgraph SaaSTier["Managed Cloud Services (Private VPC Endpoints)"]
            Redis["Managed Redis Cluster\n10.100.1.10:6379"]
            DB["Managed PostgreSQL\n10.100.1.20:5432"]
            Queue["Cloud Message Queue\n10.100.1.30:443"]
        end

        subgraph K8sTier["Kubernetes Cluster (Single-Zone, 10 Nodes)"]
            K8sIngress["Internal Ingress Controller / NLB\n10.100.2.50:80/443"]
            K8sNodes["10x K8s Worker Nodes\n10.100.2.10 - 10.100.2.19"]
            K8sSvc["Selected Core Services\n(Sample HTTP API, Auth Svc)\nClusterIP / NodePort"]
        end
    end

    BM1 ==> UDP
    BM2 ==> UDP
    BMn ==> UDP
    UDP ==> NLB
    NLB --> GW1
    NLB --> GW2
    GW1 -->|SNAT / Forward| Redis
    GW1 -->|SNAT / Forward| DB
    GW1 -->|SNAT / Forward| Queue
    GW1 -->|Forward / Route| K8sIngress
    GW2 -->|SNAT / Forward| Redis
    GW2 -->|SNAT / Forward| DB
    GW2 -->|SNAT / Forward| Queue
    GW2 -->|Forward / Route| K8sIngress
    K8sIngress --> K8sNodes
    K8sNodes --> K8sSvc
```

---

## 2. Packet Flow & SNAT Traversal (Sequence Diagram)

```mermaid
sequenceDiagram
    autonumber
    participant App as Bare-Metal App (Provider B)
    participant KernelB as Host B Kernel / wg0
    participant WAN as Public Internet (UDP)
    participant GatewayA as WireGuard Gateway A (Provider A)
    participant SaaS as Managed SaaS (Redis 10.100.1.10)
    participant K8s as K8s Sample Service (10.96.0.100)

    Note over App,KernelB: App queries Redis: 10.100.1.10:6379
    App->>KernelB: TCP SYN [src: 10.0.0.11, dst: 10.100.1.10:6379]
    KernelB->>KernelB: Route lookup matches 10.100.0.0/16 -> wg0
    KernelB->>KernelB: WireGuard encrypts payload (ChaCha20-Poly1305)
    KernelB->>WAN: UDP Datagram [src: BM_Public_IP:ephemeral, dst: GW_A_Public_IP:51820]
    WAN->>GatewayA: Ingress UDP Datagram at port 51820
    GatewayA->>GatewayA: WireGuard decrypts & verifies cryptokey
    GatewayA->>GatewayA: Emit inner IP packet to wg0
    GatewayA->>GatewayA: iptables SNAT (MASQUERADE) -> src IP: 10.100.0.254
    GatewayA->>SaaS: TCP SYN [src: 10.100.0.254, dst: 10.100.1.10:6379]
    SaaS->>GatewayA: TCP SYN-ACK [src: 10.100.1.10:6379, dst: 10.100.0.254]
    GatewayA->>GatewayA: conntrack de-NAT -> dst IP: 10.0.0.11
    GatewayA->>GatewayA: WireGuard encrypts response into wg0
    GatewayA->>WAN: UDP Datagram to BM_Public_IP
    WAN->>KernelB: Ingress UDP on Bare-Metal Host
    KernelB->>KernelB: WireGuard decrypts payload
    KernelB->>App: TCP SYN-ACK delivered to App
    Note over App,SaaS: Connection established! App sends Redis PING -> receives PONG
```

---

## 3. Mock Environment vs. Production Architecture Comparison

| Architectural Dimension | Mock Environment (Docker & Kind) | Production Target Architecture |
| :--- | :--- | :--- |
| **VPC Network** | Docker Bridge Network `provider-a-vpc` (`10.100.0.0/24`) | Cloud VPC Subnet (`10.100.0.0/16`) across private subnets |
| **SaaS Service** | Isolated Redis Container (`10.100.0.10:6379`) | Cloud-Managed Redis / ElastiCache / Cloud SQL |
| **Kubernetes Cluster** | Single-Node Kind Cluster (`kind-control-plane`) with Sample Service | 10-Node Single-Zone K8s Cluster (Managed EKS/GKE/Self-hosted) |
| **WAN / Public Internet** | Docker Bridge Network `wan-net` (`198.51.100.0/24`) | Public Internet with BGP transit routing |
| **Gateway A (Provider A)** | Docker Alpine container with Linux WireGuard kernel module | Pair of EC2/GCE c6i.xlarge instances behind Cloud NLB |
| **Gateway B / Bare Metal** | Isolated container on `baremetal-net` (`10.200.0.0/24`) | 30 physical bare-metal servers running Linux with `wg-quick` |
| **Routing & NAT** | Linux kernel `ip route` + `iptables -t nat MASQUERADE` | Cloud Route Tables + Gateway Linux `nftables` + TCP MSS Clamping |
| **Deployment Automation** | Shell scripts (`setup-mock.sh`, `verify.sh`, `teardown.sh`) | Terraform (Provider A) + Ansible Playbooks (Bare Metal) |

#!/bin/bash
set -euo pipefail

echo "=================================================="
echo " Starting Provider A WireGuard VPN Gateway"
echo "=================================================="

# Enable Linux IP Forwarding (ignore if already set by container engine)
sysctl -w net.ipv4.ip_forward=1 2>/dev/null || true

# Detect network interfaces dynamically
VPC_IF=$(ip -4 -o addr show | grep '10.100.0.' | awk '{print $2}' | head -n1)
WAN_IF=$(ip -4 -o addr show | grep '198.51.100.' | awk '{print $2}' | head -n1)

echo "Detected WAN Interface: ${WAN_IF:-unknown}"
echo "Detected VPC Interface: ${VPC_IF:-unknown}"

# WireGuard Private Key for Gateway A
WG_KEY="aEodNUyPgV2A1DaTFbLZJjNHqa3vr6FAlMpx5ooUMkk="
PEER_B_PUBKEY="Nrx8KJ2YT9KkS/j5Fsm5mUumwtFEZRFrVJ/3zD+BIxo="

# Configure WireGuard interface
ip link del dev wg0 2>/dev/null || true
ip link add dev wg0 type wireguard
ip address add 10.0.0.1/24 dev wg0
ip link set mtu 1420 dev wg0

wg set wg0 \
  listen-port 51820 \
  private-key <(echo "${WG_KEY}") \
  peer "${PEER_B_PUBKEY}" \
  allowed-ips "10.0.0.2/32,10.200.0.0/24"

ip link set up dev wg0

# Route Provider B bare-metal LAN through the tunnel
ip route replace 10.200.0.0/24 dev wg0

# NAT / Masquerade packets exiting into Provider A VPC
# This ensures SaaS (Redis) and K8s see Gateway A's VPC IP as source
if [ -n "${VPC_IF}" ]; then
  iptables -t nat -C POSTROUTING -o "${VPC_IF}" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -o "${VPC_IF}" -j MASQUERADE

  # Least-privilege FORWARD policy: only allow selected services and SaaS from wg0 -> VPC
  iptables -F FORWARD
  iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  # TCP MSS Clamping to prevent MTU blackhole drops across WAN
  iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
  # Allow diagnostic ICMP
  iptables -A FORWARD -i wg0 -o "${VPC_IF}" -p icmp -j ACCEPT
  # Allow Redis SaaS (10.100.0.10:6379)
  iptables -A FORWARD -i wg0 -o "${VPC_IF}" -d 10.100.0.10 -p tcp --dport 6379 -j ACCEPT
  # Allow selected K8s sample-service (10.100.0.20:30080)
  iptables -A FORWARD -i wg0 -o "${VPC_IF}" -d 10.100.0.20 -p tcp --dport 30080 -j ACCEPT
  # Drop all other traffic from bare-metal into Provider A VPC (including unselected K8s services & K8s API)
  iptables -A FORWARD -i wg0 -o "${VPC_IF}" -j DROP
else
  iptables -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
  iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
fi

echo "Provider A Gateway ready! wg0 active on 10.0.0.1/24 (UDP port 51820)"
wg show wg0

# Keep container running and log wg status
exec tail -f /dev/null

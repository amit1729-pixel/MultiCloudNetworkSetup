#!/bin/bash
set -euo pipefail

echo "=================================================="
echo " Starting Provider B WireGuard Gateway"
echo "=================================================="

# Enable Linux IP Forwarding (ignore if already set by container engine)
sysctl -w net.ipv4.ip_forward=1 2>/dev/null || true

# Detect network interfaces dynamically
BM_IF=$(ip -4 -o addr show | grep '10.200.0.' | awk '{print $2}' | head -n1)
WAN_IF=$(ip -4 -o addr show | grep '198.51.100.' | awk '{print $2}' | head -n1)

echo "Detected WAN Interface: ${WAN_IF:-unknown}"
echo "Detected Baremetal LAN Interface: ${BM_IF:-unknown}"

# WireGuard Private Key for Gateway B
WG_KEY="eG4aQqilzcfK4L62jPvgRC5z8Oc8XVTQiyi5rctWFkQ="
PEER_A_PUBKEY="T9v6lO7pKl8WZYTW00E6rDHDSC+4PogyoIUZdD0elDo="
PEER_A_ENDPOINT="198.51.100.10:51820"

# Configure WireGuard interface
ip link del dev wg0 2>/dev/null || true
ip link add dev wg0 type wireguard
ip address add 10.0.0.2/24 dev wg0
ip link set mtu 1420 dev wg0

wg set wg0 \
  listen-port 51820 \
  private-key <(echo "${WG_KEY}") \
  peer "${PEER_A_PUBKEY}" \
  endpoint "${PEER_A_ENDPOINT}" \
  allowed-ips "10.0.0.0/24,10.100.0.0/24,10.96.0.0/12" \
  persistent-keepalive 25

ip link set up dev wg0

# Route Provider A VPC subnet (10.100.0.0/24) via wg0
ip route replace 10.100.0.0/24 dev wg0

# SNAT packets entering the tunnel
iptables -t nat -C POSTROUTING -o wg0 -j MASQUERADE 2>/dev/null || \
iptables -t nat -A POSTROUTING -o wg0 -j MASQUERADE

# TCP MSS Clamping to prevent MTU blackholes
iptables -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

echo "Provider B Gateway ready! wg0 connected to ${PEER_A_ENDPOINT}"
wg show wg0

# Keep container running
exec tail -f /dev/null

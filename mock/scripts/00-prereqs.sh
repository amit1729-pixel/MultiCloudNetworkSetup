#!/usr/bin/env bash
set -euo pipefail

echo "=================================================="
echo " Checking Prerequisites for MultiCloud Network Mock"
echo "=================================================="

MISSING=0

check_cmd() {
  if command -v "$1" >/dev/null 2>&1; then
    echo "  [✓] Found $1: $(command -v "$1")"
  else
    echo "  [✗] Missing required command: $1"
    MISSING=1
  fi
}

check_cmd docker
check_cmd kind
check_cmd kubectl

# Check Docker Daemon
if docker info >/dev/null 2>&1; then
  echo "  [✓] Docker daemon is running"
else
  echo "  [✗] Docker daemon is not responding. Please start Docker."
  MISSING=1
fi

if [ $MISSING -eq 1 ]; then
  echo "Please install missing tools before continuing."
  exit 1
fi

echo "=================================================="
echo " All prerequisites satisfied!"
echo "=================================================="

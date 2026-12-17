#!/usr/bin/env bash
# Starts two real radio firmware nodes (Linux build, simulated LoRa PHY)
# that mesh with each other over UDP multicast. Used by the live tests and
# the Android end-to-end test. Node A: TCP 4403, node B: TCP 4404.
set -euo pipefail
IMAGE="${MESH_IMAGE:-meshtastic/meshtasticd:latest}"
docker rm -f upchat-node-a upchat-node-b >/dev/null 2>&1 || true
docker network create upchat-mesh >/dev/null 2>&1 || true
for n in a:01:4403 b:02:4404; do
  IFS=: read -r name mac port <<<"$n"
  docker run -d --restart unless-stopped --name "upchat-node-$name" --network upchat-mesh \
    -p "$port:4403" "$IMAGE" meshtasticd -s -h "02:00:00:00:00:$mac" --fsdir=/var/lib/meshtasticd >/dev/null
done
wait_port() {
  for _ in $(seq 1 60); do
    if python3 - "$1" <<'PY' 2>/dev/null; then return 0; fi
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=1); s.close()
PY
    sleep 1
  done
  echo "port $1 not ready" >&2; return 1
}
for port in 4403 4404; do
  wait_port "$port"
  # Region + UDP mesh; the node reboots (docker restarts it).
  meshtastic --host "127.0.0.1:$port" --set lora.region EU_868 --set network.enabled_protocols 1 >/dev/null 2>&1 || true
done
sleep 8
for port in 4403 4404; do
  wait_port "$port"
  for _ in $(seq 1 10); do
    out=$(meshtastic --host "127.0.0.1:$port" --get network.enabled_protocols --get lora.region 2>/dev/null || true)
    if grep -q 'network.enabled_protocols: 1' <<<"$out" && grep -q 'lora.region: 3' <<<"$out"; then
      echo "node on $port configured"; break
    fi
    sleep 3
  done
done
# Let the nodes exchange their node info over the mesh.
sleep 5

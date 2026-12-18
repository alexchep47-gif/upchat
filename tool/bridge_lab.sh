#!/usr/bin/env bash
# Internet bridge lab: an MQTT server (broker) and a third radio node C on a
# network of their own, out of radio reach of nodes A and B (tool/mesh_lab.sh).
# Node C reaches the server directly, like a radio on Wi-Fi; A reaches it only
# through the phone (UpChat's Internet bridge).
#   broker: 127.0.0.1:1883   node C: 127.0.0.1:4405
set -euo pipefail
IMAGE="${MESH_IMAGE:-meshtastic/meshtasticd:latest}"
BROKER_IMAGE="${BROKER_IMAGE:-eclipse-mosquitto:2}"
ROOT="${BRIDGE_ROOT:-upchat}"
docker rm -f upchat-broker upchat-node-c >/dev/null 2>&1 || true
docker network create upchat-far >/dev/null 2>&1 || true
conf="$(mktemp -d)/mosquitto.conf"
printf 'listener 1883 0.0.0.0\nallow_anonymous true\n' >"$conf"
chmod 644 "$conf"
docker run -d --name upchat-broker --network upchat-far -p 1883:1883 \
  -v "$conf:/mosquitto/config/mosquitto.conf:ro" "$BROKER_IMAGE" >/dev/null
docker run -d --restart unless-stopped --name upchat-node-c --network upchat-far \
  -p 4405:4403 "$IMAGE" meshtasticd -s -h "02:00:00:00:00:03" --fsdir=/var/lib/meshtasticd >/dev/null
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
wait_port 1883
wait_port 4405
mt() { meshtastic --host 127.0.0.1:4405 "$@" >/dev/null 2>&1 || true; }
mt --set lora.region EU_868
sleep 8; wait_port 4405
# Radios drop what crossed the Internet unless told otherwise.
mt --set lora.ignore_mqtt false --set lora.config_ok_to_mqtt true
sleep 8; wait_port 4405
mt --set-owner "Lab Charlie" --set-owner-short CHA
sleep 8; wait_port 4405
mt --set mqtt.enabled true --set mqtt.address upchat-broker --set mqtt.username "" --set mqtt.password "" \
   --set mqtt.encryption_enabled true --set mqtt.root "$ROOT" --set mqtt.proxy_to_client_enabled false
sleep 8; wait_port 4405
mt --ch-index 0 --ch-set uplink_enabled true --ch-set downlink_enabled true
sleep 8; wait_port 4405
ok=0
for _ in $(seq 1 10); do
  out=$(meshtastic --host 127.0.0.1:4405 --get mqtt --get lora.region --get lora.ignore_mqtt 2>/dev/null || true)
  if grep -q 'lora.region: 3' <<<"$out" && grep -q "root: $ROOT" <<<"$out" && grep -q 'ignore_mqtt: False' <<<"$out"; then
    echo "node C configured"; ok=1; break
  fi
  sleep 3
done
[ "$ok" = 1 ] || { echo "node C not configured: $out" >&2; exit 1; }
# A config reboot inside meshtasticd does not bring its MQTT link back up:
# restart the container so node C really connects to the broker.
docker restart upchat-node-c >/dev/null
wait_port 4405
for _ in $(seq 1 30); do
  if docker logs --since 2m upchat-node-c 2>&1 | grep -q "MQTT connected"; then echo "node C on broker"; break; fi
  sleep 2
done
docker logs --since 2m upchat-node-c 2>&1 | grep -q "MQTT connected" || { echo "node C never reached the broker" >&2; exit 1; }
echo "Internet bridge lab ready (broker 1883, node C 4405)"

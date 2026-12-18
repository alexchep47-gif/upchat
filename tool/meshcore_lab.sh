#!/usr/bin/env bash
# Starts two MeshCore companion radios running the official firmware
# (tool/meshcore_lab, built for Linux). They mesh with each other over UDP and
# serve the companion protocol on TCP like Wi-Fi companions:
#   node A: 127.0.0.1:5000   node B: 127.0.0.1:5001
# Usage: tool/meshcore_lab.sh [start|stop]   (MESHCORE_LAB_FRESH=1 wipes their storage)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
lab="$here/meshcore_lab"
run="${MESHCORE_LAB_DIR:-$lab/build/run}"
stop() {
  for n in a b; do
    if [ -f "$run/$n.pid" ]; then kill "$(cat "$run/$n.pid")" 2>/dev/null || true; rm -f "$run/$n.pid"; fi
  done
}
if [ "${1:-start}" = stop ]; then stop; exit 0; fi
"$lab/build.sh"
stop
[ "${MESHCORE_LAB_FRESH:-0}" = 1 ] && rm -rf "$run"
mkdir -p "$run"
start() { # name tcp air peer label
  nohup "$lab/build/meshcore_node" --dir "$run/$1" --tcp "$2" --air "$3" --peer "$4" --name "$5" \
    >"$run/$1.log" 2>&1 &
  echo $! >"$run/$1.pid"
}
start a 5000 47001 47002 "Lab Alpha"
start b 5001 47002 47001 "Lab Bravo"
for port in 5000 5001; do
  for _ in $(seq 1 30); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then echo "MeshCore companion ready on $port"; break; fi
    sleep 0.3
  done
done

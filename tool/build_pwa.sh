#!/usr/bin/env bash
# Builds the installable web app (PWA) into build/web.
#   tool/build_pwa.sh [base-href]     e.g. tool/build_pwa.sh /upchat/
# Everything is served from the app's own origin (no CDN), so it keeps
# working offline once opened.
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="${1:-/}"
APP_VERSION="$(grep '^version:' pubspec.yaml | awk '{print $2}' | cut -d+ -f1)"
flutter build web --release --dart-define=UPCHAT_VERSION="$APP_VERSION" --no-web-resources-cdn --no-wasm-dry-run --base-href "$BASE"
cd build/web
VERSION="$(grep '^version:' ../../pubspec.yaml | awk '{print $2}')-$(sha256sum main.dart.js | cut -c1-12)"
# Pre-cached at install: everything but the graphics engines (the page
# reports which one it uses) and debug symbols.
CORE="$(find . -type f ! -name '.*' ! -path './canvaskit/*' ! -name '*.symbols' ! -name 'sw.js' ! -name 'flutter_service_worker.js' \
  | sed 's|^\./||' | sort | python3 -c 'import json,sys; print(json.dumps(["./"] + [l.strip() for l in sys.stdin if l.strip()]))')"
python3 - "$VERSION" "$CORE" <<'PY'
import sys
v, core = sys.argv[1], sys.argv[2]
s = open('sw.js').read().replace('__UPCHAT_VERSION__', v).replace('__UPCHAT_CORE__', core)
open('sw.js', 'w').write(s)
PY
rm -f flutter_service_worker.js
echo "PWA ready in build/web ($VERSION)"

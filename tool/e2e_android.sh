#!/usr/bin/env bash
# Runs the Android end-to-end test on a running emulator.
#
# The test closes the app's window (like a swipe away from the recent apps)
# to check that messages still arrive. An app cannot reopen its own window
# from the background, so this script does it when the test asks, by
# writing UPCHAT_REOPEN to the log.
#
#   tool/e2e_android.sh emulator-5554 --dart-define=MESH_NODE_A=… --dart-define=MESH_NODE_B=…
set -euo pipefail
device="$1"
shift

adb -s "$device" logcat -c || true
(
  adb -s "$device" logcat -v brief 2>/dev/null | while IFS= read -r line; do
    case "$line" in
      *UPCHAT_REOPEN*)
        echo "Réouverture de la fenêtre demandée par le test"
        adb -s "$device" shell am start -n com.upchat.app/.MainActivity >/dev/null || true
        ;;
    esac
  done
) &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true; pkill -P "$watcher" 2>/dev/null || true' EXIT

flutter test integration_test/app_e2e_test.dart -d "$device" "$@" --reporter expanded

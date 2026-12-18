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
  # Poll the log rather than streaming it: a piped logcat can hold lines back.
  while sleep 1; do
    if adb -s "$device" logcat -d 2>/dev/null | grep -q UPCHAT_REOPEN; then
      echo "Réouverture de la fenêtre demandée par le test"
      adb -s "$device" logcat -c || true
      adb -s "$device" shell am start -W -a android.intent.action.MAIN \
        -c android.intent.category.LAUNCHER -n com.upchat.app/.MainActivity || true
    fi
  done
) &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true; pkill -P "$watcher" 2>/dev/null || true' EXIT

flutter test integration_test/app_e2e_test.dart -d "$device" "$@" --reporter expanded

#!/usr/bin/env bash
# Runs the Android end-to-end test on a running emulator.
#
# The test closes the app's window (like a swipe away from the recent apps)
# to check that messages still arrive. An app cannot reopen its own window
# from the background, so this script does it when the test asks, by
# printing UPCHAT_REOPEN.
#
#   tool/e2e_android.sh emulator-5554 --dart-define=MESH_NODE_A=… --dart-define=MESH_NODE_B=…
set -euo pipefail
device="$1"
shift

# The test's prints come back through flutter test's output (not logcat),
# so watch that output for the request.
flutter test integration_test/app_e2e_test.dart -d "$device" "$@" --reporter expanded 2>&1 |
  while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
      *UPCHAT_REOPEN*)
        echo "Réouverture de la fenêtre demandée par le test"
        adb -s "$device" shell am start -W -a android.intent.action.MAIN \
          -c android.intent.category.LAUNCHER -n com.upchat.app/.MainActivity </dev/null || true
        ;;
    esac
  done

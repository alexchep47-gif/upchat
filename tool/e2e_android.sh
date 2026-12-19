#!/usr/bin/env bash
# Runs the Android end-to-end test on a running emulator.
#
# The test closes the app's window (like a swipe away from the recent apps)
# to check that messages still arrive. An app cannot reopen its own window
# from the background, so this script does it when the test asks, by
# printing UPCHAT_REOPEN. It also takes real screenshots when the test
# prints UPCHAT_SHOT (screen or notification shade).
#
#   tool/e2e_android.sh emulator-5554 --dart-define=PEER_ADDRESS=10.0.2.2:47860
set -euo pipefail
device="$1"
shift

shots="${SHOTS_DIR:-build/android-shots}"
mkdir -p "$shots"

# The test's prints come back through flutter test's output (not logcat),
# so watch that output for its requests.
set +e
flutter test "${E2E_TEST:-integration_test/phones_e2e_test.dart}" -d "$device" "$@" --reporter expanded 2>&1 |
  while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
      *UPCHAT_REOPEN*)
        echo "Réouverture de la fenêtre demandée par le test"
        adb -s "$device" shell am start -W -a android.intent.action.MAIN \
          -c android.intent.category.LAUNCHER -n com.upchat.app/.MainActivity </dev/null || true
        ;;
      *UPCHAT_GRANT*)
        # What a person does by tapping "Allow" in the system dialogs.
        for perm in CAMERA RECORD_AUDIO ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION; do
          adb -s "$device" shell pm grant com.upchat.app android.permission.$perm </dev/null || true
        done
        adb -s "$device" shell dpm set-active-admin --user 0 com.upchat.app/.SosAdminReceiver </dev/null || true
        echo "Permissions accordées"
        ;;
      *UPCHAT_SHOT*)
        read -r kind name <<<"${line##*UPCHAT_SHOT }"
        if [ "$kind" = shade ]; then
          adb -s "$device" shell cmd statusbar expand-notifications </dev/null || true
          sleep 2
        fi
        adb -s "$device" exec-out screencap -p </dev/null >"$shots/$name.png" || true
        [ "$kind" = shade ] && { adb -s "$device" shell cmd statusbar collapse </dev/null || true; }
        echo "Capture $name"
        ;;
    esac
  done
status=${PIPESTATUS[0]}
set -e
exit "$status"

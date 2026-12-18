#!/usr/bin/env bash
# Runs the Android end-to-end test on a running emulator.
#
shots="${SHOTS_DIR:-build/android-shots}"
mkdir -p "$shots"

# The test's prints come back through flutter test's output (not logcat),
# so watch that output for its requests.
set +e
flutter test integration_test/app_e2e_test.dart -d "$device" "$@" --reporter expanded 2>&1 |
  while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
      *UPCHAT_REOPEN*)
        echo "Réouverture de la fenêtre demandée par le test"
        adb -s "$device" shell am start -W -a android.intent.action.MAIN \
          -c android.intent.category.LAUNCHER -n com.upchat.app/.MainActivity </dev/null || true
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

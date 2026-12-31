#!/usr/bin/env bash
# Android-emulator tier of NOTIF-023: a notification site hidden behind
# another site for minutes still takes a message, with no reload. The macOS,
# iOS and Linux jobs run the same file.
set -euo pipefail
. "$(dirname "$0")/lib/android_tier.sh"

pick_device "${1:-}"
run_tier integration_test/offscreen_notification_test.dart 15

#!/usr/bin/env bash
# Android-emulator integration tier (INTEG-010): the white-screen pixel
# scenarios and the SEC-045 cross-origin iframe bridge-attribution test,
# against the first connected device/emulator.
set -euo pipefail
. "$(dirname "$0")/lib/android_tier.sh"

pick_device "${1:-}"
run_tier integration_test/white_screen_test.dart integration_test/sec045_iframe_attribution_test.dart 25

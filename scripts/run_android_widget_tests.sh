#!/usr/bin/env bash
# Android-emulator home screen widget tier (HSW-002): the webspace widget in a
# real AppWidgetHost, which fetches a list's items from the widget's service
# and keeps them by the list's intent. Robolectric has no host, so a folder
# that showed another folder's sites, or none, passed every JVM test.
# Run before the integration bundle is installed: a connected test uninstalls
# the app when it ends.
set -euo pipefail
cd "$(dirname "$0")/../android"
timeout 1800 ./gradlew --no-daemon :app:connectedFdroidDebugAndroidTest \
  -Pandroid.testInstrumentationRunnerArguments.class=org.codeberg.theoden8.webspace.homewidget.WidgetHostTest

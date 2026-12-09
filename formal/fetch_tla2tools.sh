#!/usr/bin/env bash
# usage: fetch_tla2tools.sh <path>
# Puts the pinned TLC jar at <path>, replacing a file there that is not it;
# every script that runs TLC gets it here.
#
# Pinned by tag and sha256: a run's remembered verdict is keyed by the jar's
# sha (check.sh), so a jar that moves under `latest` turns every cache cold,
# and a new release may word a verdict differently (v1.8.0 prints
# "Temporal property X was violated" where earlier ones printed
# "Temporal properties were violated").
#
# Retried: a single 504 from GitHub's release-asset CDN otherwise takes the
# whole validate job down before a single model runs.
set -euo pipefail
JAR="${1:?usage: fetch_tla2tools.sh <path>}"
TAG=v1.8.0
SHA=28db9aefb82351b746c3d87cfab58a9c82ae704ebcc9ee7544b79e68462d6f1b
matches() { [ -f "$1" ] && [ "$(sha256sum <"$1" | cut -d' ' -f1)" = "$SHA" ]; }
! matches "$JAR" || exit 0
echo "Fetching tla2tools.jar $TAG…"
tmp="$(mktemp "$JAR.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
curl -fsSL --retry 4 --retry-delay 2 -o "$tmp" \
  "https://github.com/tlaplus/tlaplus/releases/download/$TAG/tla2tools.jar"
matches "$tmp" || { echo "tla2tools.jar $TAG does not have sha256 $SHA" >&2; exit 1; }
mv "$tmp" "$JAR"

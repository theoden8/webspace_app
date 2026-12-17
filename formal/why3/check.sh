#!/usr/bin/env bash
# The Why3 check (formal/why3/): each engine check.py names is proved from
# the Kernel its Dart source compiles to, against its <engine>.spec.mlw, and
# each mistake planted in a copy of its source is caught where it names.
#
# Needs why3 with Z3 (`why3 config detect`), git, Python 3 and the app's
# Dart (DART, default `fvm dart`) after `pub get`. package:kernel is read at
# the SDK tag of that Dart, fetched once into FORMAL_CACHE, where the proofs
# are remembered too (check.py), so a run proves only what changed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/build/formal/why3"
CACHE="${FORMAL_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/webspace-formal}"
DART="${DART:-fvm dart}"

grep -q '^Z3 ' <<<"$(why3 config list-provers 2>/dev/null)" || {
  echo "formal/why3 needs Z3 among why3's provers (why3 config detect)" >&2; exit 2; }
version="$($DART --version 2>&1 | sed -n 's/^Dart SDK version: \([^ ]*\).*/\1/p')"
[ -n "$version" ] || { echo "formal/why3: no version from $DART --version" >&2; exit 2; }
sdk="$CACHE/dart-sdk-src/$version"
if [ ! -f "$sdk/pkg/kernel/lib/kernel.dart" ]; then
  rm -rf "${sdk:?}.part"
  git clone --quiet --depth 1 --branch "$version" --filter=blob:none --sparse \
    https://github.com/dart-lang/sdk.git "$sdk.part"
  git -C "$sdk.part" sparse-checkout set pkg/kernel pkg/_fe_analyzer_shared
  rm -rf "${sdk:?}"
  mv "$sdk.part" "$sdk"
fi
rm -rf "${OUT:?}"
python3 -I "$ROOT/formal/why3/check.py" --root "$ROOT" --sdk "$sdk" --out "$OUT" --dart "$DART" \
  --cache "$CACHE/why3"

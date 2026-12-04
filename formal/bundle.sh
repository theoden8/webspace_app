#!/usr/bin/env bash
# Carries what a passing ./formal/verify.sh remembered to a machine that has
# none of it, so a fresh checkout there reruns only what its own change reaches
# ("Carried runs" in README.md).
#
#   bundle.sh export <file>   after a full verify passed in this checkout: the
#                             TLC, replay and proof memos that run read or
#                             wrote, the recorded times, and the schedule
#                             shards with their keys and logs
#   bundle.sh import <file>   before ./formal/verify.sh --resume
#
# A memo is named for every input its run read, so an imported one answers
# only a run whose inputs are the same; a shard is kept only while its key is.
# A memo nothing has asked for in a fortnight is dropped, so an import dates
# its files now, not when the bundle was made.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/formal"
CACHE="${FORMAL_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/webspace-formal}"
# check_proofs.sh's default, from formal/proofs/ where it runs.
TLAPM="${TLAPM_CACHE_DIR:-$ROOT/formal/proofs/.tlacache}"

usage() { echo "usage: $0 export|import <file>" >&2; exit 2; }
[ $# -eq 2 ] || usage
file="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"

case "$1" in
  export)
    # verify.sh stamps .started as a full run begins and .passed as it
    # passes; every memo that run used it touched, and no other since.
    [ -f "$OUT/.passed" ] && [ "$OUT/.passed" -nt "$OUT/.started" ] || {
      echo "no full ./formal/verify.sh has passed in $ROOT since it last started" >&2
      exit 1
    }
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT
    mkdir -p "$stage/cache" "$stage/tlapm" "$stage/steps"
    for d in memo replay; do
      [ -d "$CACHE/$d" ] || continue
      mkdir -p "$stage/cache/$d"
      find "$CACHE/$d" -maxdepth 1 -type f ! -name '.*' -newer "$OUT/.started" \
        -exec cp -p {} "$stage/cache/$d/" \;
    done
    [ -d "$CACHE/times" ] && cp -pR "$CACHE/times" "$stage/cache/"
    if [ -d "$TLAPM/memo" ]; then
      mkdir -p "$stage/tlapm/memo"
      find "$TLAPM/memo" -maxdepth 1 -type f ! -name '.*' -newer "$OUT/.started" \
        -exec cp -p {} "$stage/tlapm/memo/" \;
    fi
    [ -d "$OUT/steps" ] && cp -pR "$OUT/steps/." "$stage/steps/"
    mkdir -p "$stage/logs"
    find "$OUT" -maxdepth 1 -name 'steps.*.log' -exec cp -p {} "$stage/logs/" \;
    tar -czf "$file" -C "$stage" cache tlapm steps logs
    echo "exported $(find "$stage" -type f | wc -l | tr -d ' ') files to $file ($(du -h "$file" | cut -f1))"
    ;;
  import)
    [ -f "$file" ] || { echo "no bundle at $file" >&2; exit 1; }
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT
    tar -xzf "$file" -C "$stage" --touch
    mkdir -p "$CACHE" "$TLAPM" "$OUT/steps"
    cp -R "$stage/cache/." "$CACHE/"
    cp -R "$stage/tlapm/." "$TLAPM/"
    cp -R "$stage/steps/." "$OUT/steps/"
    [ -d "$stage/logs" ] && cp -R "$stage/logs/." "$OUT/"
    echo "imported $(find "$stage" -type f | wc -l | tr -d ' ') files from $file; run ./formal/verify.sh --resume"
    ;;
  *) usage ;;
esac

#!/usr/bin/env bash
# Assert the Linux bundle carries the built-in Tor (TOR-027) as
# linux/tor.cmake builds it: a tor that runs from lib/tor/ with the
# libraries it links beside it, its notices, no GeoIP table (LICENSE-002), a
# client build without tor's GPL-only modules (LICENSE-001), and the one
# pluggable transport the build makes, lyrebird, held by
# `go/iptproxy/build.sh check-lyrebird` to what that script checks it built
# (LICENSE-001, TOR-016); and an OpenSSL linked in from 3.5 on, its notice
# beside it, which tor's relay links ask the hybrid X25519MLKEM768 group of
# (TOR-028), as tor says once it runs. With WEBSPACE_LYREBIRD=none, the variable
# linux/tor.cmake builds without it by, no transport at all. The real-tor tier
# then drives them (test/managed_tor_real_test.dart with WS_TOR_BESIDE).
set -euo pipefail

bundle="${1:?usage: verify_tor_shipped.sh <bundle dir>}"
dir="$bundle/lib/tor"
root="$(cd "$(dirname "$0")/.." && pwd)"

[ -x "$dir/tor" ] || { echo "::error::$dir/tor is missing or not executable" >&2; exit 1; }
[ -f "$dir/docs/tor.txt" ] || { echo "::error::$dir/docs/tor.txt is missing" >&2; exit 1; }

tables=$(find "$bundle" -iname 'geoip*' -print)
if [ -n "$tables" ]; then
  echo "::error::the bundle carries GeoIP data, which is downloaded on the device (LICENSE-002):" >&2
  printf '%s\n' "$tables" >&2
  exit 1
fi

transports="$dir/pluggable_transports"
if [ "${WEBSPACE_LYREBIRD:-}" = none ]; then
  if [ -e "$transports" ]; then
    echo "::error::$transports ships, but WEBSPACE_LYREBIRD=none builds no transport:" >&2
    ls -la "$transports" >&2
    exit 1
  fi
else
  if [ ! -x "$transports/lyrebird" ]; then
    echo "::error::$transports/lyrebird is missing: linux/tor.cmake builds it with a go command," \
      "or WEBSPACE_LYREBIRD=none builds and checks without it" >&2
    exit 1
  fi
  others=$(find "$transports" -mindepth 1 ! -path "$transports/lyrebird")
  if [ -n "$others" ]; then
    echo "::error::$transports carries more than the lyrebird the build makes:" >&2
    printf '%s\n' "$others" >&2
    exit 1
  fi
  missing=$(ldd "$transports/lyrebird" | grep 'not found' || true)
  if [ -n "$missing" ]; then
    echo "::error::lyrebird links libraries the system lacks:" >&2
    printf '%s\n' "$missing" >&2
    exit 1
  fi
  sh "$root/go/iptproxy/build.sh" check-lyrebird "$dir"
fi

missing=$(LD_LIBRARY_PATH="$dir" ldd "$dir/tor" | grep 'not found' || true)
if [ -n "$missing" ]; then
  echo "::error::tor links libraries neither lib/tor nor the system has:" >&2
  printf '%s\n' "$missing" >&2
  exit 1
fi
for lib in "$dir"/*.so*; do
  [ -e "$lib" ] || continue
  if [ "$(find "$dir/docs" -name '*.txt' ! -name tor.txt ! -name lyrebird.txt | wc -l)" -eq 0 ]; then
    echo "::error::$lib ships with no notice in $dir/docs" >&2
    exit 1
  fi
done

# tor builds its proof-of-work module only with --enable-gpl, which makes the
# program GPL.
modules=$(LD_LIBRARY_PATH="$dir" "$dir/tor" --list-modules)
if grep -qx 'pow: yes' <<<"$modules"; then
  echo "::error::$dir/tor was configured with --enable-gpl:" >&2
  printf '%s\n' "$modules" >&2
  exit 1
fi

# TOR-028: OpenSSL is linux/tor.cmake's, linked in, at 3.5 or later; the
# machine's would be whatever the machine has.
linked=$(readelf -d "$dir/tor" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
if grep -qE '^lib(ssl|crypto)\.so' <<<"$linked"; then
  echo "::error::$dir/tor links the machine's OpenSSL, not the static one linux/tor.cmake builds (TOR-028):" >&2
  printf '%s\n' "$linked" >&2
  exit 1
fi
[ -f "$dir/docs/openssl.txt" ] || { echo "::error::$dir/docs/openssl.txt is missing (TOR-028)" >&2; exit 1; }
openssl=$(LD_LIBRARY_PATH="$dir" "$dir/tor" --library-versions | awk '$1 == "OpenSSL" { print $2 }')
if ! printf '3.5.0\n%s\n' "$openssl" | sort -C -V; then
  echo "::error::$dir/tor is built on OpenSSL '${openssl}', which has no ML-KEM; 3.5 or later (TOR-028)" >&2
  exit 1
fi
# What tor asks of its links, from its own log, with its network off so
# nothing leaves the machine.
probe=$(mktemp -d)
trap 'kill "${tor_pid:-}" 2>/dev/null || true; rm -rf "$probe"' EXIT
mkdir -m 700 "$probe/data"
: > "$probe/torrc"
LD_LIBRARY_PATH="$dir" "$dir/tor" -f "$probe/torrc" --defaults-torrc "$probe/torrc" \
  --DataDirectory "$probe/data" --SocksPort 0 --DisableNetwork 1 --ClientOnly 1 \
  --Log 'notice stdout' > "$probe/log" 2>&1 &
tor_pid=$!
groups=""
for _ in $(seq 60); do
  groups=$(sed -n 's/.*Set list of supported TLS groups to: //p' "$probe/log")
  [ -n "$groups" ] && break
  kill -0 "$tor_pid" 2>/dev/null || break
  sleep 0.5
done
kill "$tor_pid" 2>/dev/null || true
wait "$tor_pid" 2>/dev/null || true
if ! grep -q 'X25519MLKEM768' <<<"$groups"; then
  echo "::error::$dir/tor does not offer X25519MLKEM768 on its links (TOR-028); it set '${groups}':" >&2
  cat "$probe/log" >&2
  exit 1
fi

version=$(LD_LIBRARY_PATH="$dir" "$dir/tor" --version | head -1)
echo "OK: $version at $dir, on OpenSSL $openssl, TLS groups $groups"
printf '%s\n' "$modules"

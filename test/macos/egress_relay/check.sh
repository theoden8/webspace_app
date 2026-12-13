#!/usr/bin/env bash
# Runs the egress relay (network-interface NETIF-002 to NETIF-007,
# native/egress_relay/egress_relay_core.cc) as the macOS runner builds it, over
# real sockets, driven as a site's webview drives it
# (test/native/egress_relay/harness.cc). Its Darwin paths (IP_BOUND_IF, the
# 127.0.0.1 listener, mDNSResponder's scoped resolver) run nowhere else: the
# Linux check builds the other arm of each, and the app build only compiles
# them.
#
# Two feth pairs, A and B, with 198.51.100.0/24 routed through a gateway on B
# and, scoped to A, through one on A: a connection the relay binds to A must
# leave by A, which a capture on each link shows by the gateway it asks for. Making them needs root (sudo), which CI's macOS runner has.
# Names resolve through the primary interface's own resolver, so the DNS
# scenarios need the network, as the runner has.
#
# It then builds the source with each planted mistake below and fails unless
# the harness catches every one.
#
# Skips (0) off macOS, or when clang++ is missing, and fails instead with
# CI=true, so in CI it is a gate and not a skip.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

missing() {
  if [ "${CI:-}" = "true" ]; then
    echo "egress_relay check: $1" >&2
    exit 1
  fi
  echo "egress_relay check: $1, skipping"
  exit 0
}

[ "$(uname -s)" = Darwin ] || missing "not macOS"
command -v clang++ > /dev/null || missing "clang++ is missing"
timeout_bin="$(command -v timeout || command -v gtimeout || true)"
limit() {
  if [ -n "$timeout_bin" ]; then "$timeout_bin" 60 "$@"; else "$@"; fi
}

work="$(mktemp -d /tmp/ws-egress.XXXXXX)"
link_a=feth4200
link_b=feth4202
made=()
pids=()
cleanup() {
  for pid in "${pids[@]+"${pids[@]}"}"; do kill "$pid" 2> /dev/null || true; done
  for l in "${made[@]+"${made[@]}"}"; do sudo -n ifconfig "$l" destroy 2> /dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT

core="$root/native/egress_relay/egress_relay_core.cc"
build() {
  local source="$1" out="$2"
  clang++ -std=c++14 -Wall -Werror -O1 -pthread -o "$out" \
    "$root/test/native/egress_relay/harness.cc" \
    -DEGRESS_SOURCE="\"$source\"" -I"$root/native/egress_relay"
}
build "$core" "$work/harness"

primary="$(route -n get default 2> /dev/null | awk '/interface:/ { print $2 }')"
[ -n "$primary" ] || missing "no default route"
echo "primary interface: $primary"
# What the scoped resolvers are, for a reader of a red DNS scenario.
scutil --dns | sed -n '/for scoped queries/,$p' | grep -E 'resolver|nameserver|if_index|flags' | head -20 || true

links=false
if sudo -n true 2> /dev/null && sudo -n ifconfig feth4200 create 2> /dev/null; then
  made+=(feth4200)
  for l in feth4201 feth4202 feth4203; do sudo -n ifconfig "$l" create; made+=("$l"); done
  sudo -n ifconfig feth4200 peer feth4201
  sudo -n ifconfig feth4202 peer feth4203
  sudo -n ifconfig feth4200 inet 10.211.1.1 netmask 255.255.255.0 up
  sudo -n ifconfig feth4201 up
  sudo -n ifconfig feth4202 inet 10.211.2.1 netmask 255.255.255.0 up
  sudo -n ifconfig feth4203 up
  # route(8) exits 0 when the kernel refuses a route, so each is read back.
  sudo -n route -n add -net 198.51.100.0/24 10.211.2.2 > /dev/null
  sudo -n route -n add -net 198.51.100.0/24 10.211.1.2 -ifscope "$link_a" > /dev/null
  global="$(route -n get 198.51.100.7 | awk '/interface:/ { print $2 }')"
  scoped="$(route -n get -ifscope "$link_a" 198.51.100.7 | awk '/interface:/ { print $2 }')"
  if [ "$global" != "$link_b" ] || [ "$scoped" != "$link_a" ]; then
    netstat -rn -f inet | grep -E '198\.51\.100|10\.211' || true
    echo "egress_relay check: the test routes did not land (by $global, scoped $scoped)" >&2
    exit 1
  fi
  links=true
elif [ "${CI:-}" = "true" ]; then
  echo "egress_relay check: no feth links without root" >&2
  exit 1
fi

# Runs [harness] in [scenario]; its exit status.
run() {
  local harness="$1" scenario="$2"
  case "$scenario" in
    leaves_by | down)
      # What each link sends, from a capture: Darwin's neighbour table lists
      # no unanswered entry, but the request for the link's gateway is on the
      # wire. Bound to A, the dial asks for A's gateway on A and nothing on B.
      if [ "$scenario" = down ]; then sudo -n ifconfig "$link_a" down; fi
      sudo -n arp -d 10.211.1.2 > /dev/null 2>&1 || true
      sudo -n arp -d 10.211.2.2 > /dev/null 2>&1 || true
      local captures=()
      for l in "$link_a" "$link_b"; do
        sudo -n tcpdump -n -l -i "$l" arp > "$work/$scenario-$l.cap" 2>&1 &
        captures+=($!)
      done
      sleep 1
      local status=0
      WS_LINK_A="$link_a" WS_LINK_B="$link_b" limit "$harness" "$scenario" || status=$?
      sleep 1
      for pid in "${captures[@]}"; do sudo -n kill "$pid" 2> /dev/null || true; done
      wait "${captures[@]}" 2> /dev/null || true
      sudo -n ifconfig "$link_a" up
      local on_a=false on_b=false
      grep -q 'who-has 10.211.1.2' "$work/$scenario-$link_a.cap" && on_a=true
      grep -q 'who-has' "$work/$scenario-$link_b.cap" && on_b=true
      if [ "$status" = 0 ]; then
        if [ "$on_b" = true ]; then
          echo "FAIL the connection left by $link_b, not $link_a"
          status=1
        elif [ "$scenario" = leaves_by ] && [ "$on_a" != true ]; then
          echo "FAIL the connection left by no link, not $link_a"
          status=1
        elif [ "$scenario" = down ] && [ "$on_a" = true ]; then
          echo "FAIL a down link sent towards $link_a"
          status=1
        fi
      fi
      if [ "$status" != 0 ]; then
        for l in "$link_a" "$link_b"; do
          echo "-- $l:"
          ifconfig "$l" | grep -E 'flags|status|inet ' || true
          sed 's/^/   /' "$work/$scenario-$l.cap" || true
        done
        echo "-- routes:"; netstat -rn -f inet | grep -E '198\.51\.100|10\.211' || true
      fi
      return "$status"
      ;;
    vectors)
      WS_EGRESS_VECTORS="$root/test/fixtures/egress_credentials.tsv" limit "$harness" "$scenario"
      ;;
    *)
      WS_LINK_PRIMARY="$primary" WS_DNS_NAME=example.com limit "$harness" "$scenario"
      ;;
  esac
}

# What each scenario verifies: vectors and direct, NETIF-004 (the credential
# names the route, and the relay carries it); bad_secret, NETIF-004 and
# LEAK-009 (an unattributable caller is refused); absent and down, NETIF-002
# (no route while the interface is gone); bound_elsewhere and leaves_by,
# NETIF-003 (bound to the interface, by IP_BOUND_IF); dns_on_link,
# no_resolver and overlay, NETIF-007 (names only through the link's own
# resolver); socks_upstream and http_upstream, NETIF-005 (a proxy dialled
# over the interface).
scenarios=(vectors direct bad_secret absent bound_elsewhere dns_on_link no_resolver overlay socks_upstream http_upstream)
if [ "$links" = true ]; then
  scenarios+=(leaves_by down)
else
  echo "egress_relay check: no feth links here, the leaves_by and down scenarios skip"
fi
failed=0
for scenario in "${scenarios[@]}"; do
  echo "== $scenario"
  run "$work/harness" "$scenario" || failed=1
done
[ "$failed" = 0 ] || { echo "egress_relay check: FAILED" >&2; exit 1; }

# Each planted mistake: a name, the scenario that must catch it, and the sed
# script that plants it.
plant() {
  local name="$1" scenario="$2"
  shift 2
  if [ "$links" != true ] && { [ "$scenario" = leaves_by ] || [ "$scenario" = down ]; }; then
    echo "== planted: $name ($scenario) skips without feth links"
    return 0
  fi
  local planted="$work/$name.cc"
  sed "$@" "$core" > "$planted"
  if cmp -s "$planted" "$core"; then
    echo "egress_relay check: the edit for $name no longer applies" >&2
    exit 1
  fi
  build "$planted" "$work/harness_$name"
  echo "== planted: $name ($scenario)"
  if run "$work/harness_$name" "$scenario" > "$work/$name.log" 2>&1; then
    cat "$work/$name.log"
    echo "egress_relay check: the harness missed the planted $name" >&2
    exit 1
  fi
  grep '^FAIL' "$work/$name.log" | sed 's/^/  caught: /'
}

# BSD sed: -e scripts only, no GNU extensions.
plant unbound bound_elsewhere \
  -e 's/^  const int scope = static_cast<int>(index);/  const int scope = 0 * static_cast<int>(index);/'
plant unbound_leaves leaves_by \
  -e 's/^  const int scope = static_cast<int>(index);/  const int scope = 0 * static_cast<int>(index);/'
plant any_secret bad_secret \
  -e 's/^  if (!SecretMatches(secret, given)) return false;/  if (!SecretMatches(secret, given) \&\& false) return false;/'
plant any_link_dns no_resolver \
  -e 's/^                            link.index, protocols, name.c_str(), OnAddress,/                            0 * link.index, protocols, name.c_str(), OnAddress,/' \
  -e 's/^  if (interface != lookup->link->index && interface != 0) return;/  (void)interface;/'
plant percent_kept vectors \
  -e 's/^    route->password = Unescape(password.substr(dot + 1));/    route->password = password.substr(dot + 1); (void)\&Unescape;/'
plant http_as_socks http_upstream \
  -e 's/^  if (route.kind == UpstreamKind::kHttp) {/  if (route.kind == UpstreamKind::kHttp \&\& false) {/'
# Not planted here: an overlay name let through to the resolver. On Darwin
# mDNSResponder refuses .onion itself and no resolver answers .i2p, so the
# reply is the one the relay gives; the code is shared, and the Linux check,
# whose stand-in resolver answers every name, catches both.
echo "egress_relay check: passed, and caught every planted mistake it could run"

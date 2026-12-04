#!/usr/bin/env bash
# Runs webspace-confine (PLATFORM-015, TOR-029, linux/webspace_confine.cc)
# on this kernel: a confined program reads the system's files and the
# places it is given, and nothing else of a home directory; writes only
# where it is given; makes no TCP connection under --no-tcp; makes no
# namespace; types nothing into a terminal; and the web process profile
# gives a page's process the bundle, fonts and GStreamer's registry and no
# TCP. The Dart tiers never reach this code, and the Linux build only
# compiles it.
#
# It then builds the source with each planted mistake below and fails unless
# the checks catch every one.
#
# Needs a C++ compiler, python3 and a kernel with Landlock. Skips (0) when any
# is missing, and fails instead with CI=true, so in CI it is a gate and not a
# skip.
#
# A planted mistake that lets namespaces through is caught only where this
# machine opens them itself: a container's own seccomp profile (Docker's)
# refuses them with the same EPERM. There it is reported as not reachable,
# unless WEBSPACE_CONFINE_PLANTS=all, which a VM runner sets so that it fails.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
src="$root/linux/webspace_confine.cc"

missing() {
  if [ "${CI:-}" = "true" ]; then
    echo "confine check: $1" >&2
    exit 1
  fi
  echo "confine check: $1, skipping"
  exit 0
}

cxx="$(command -v clang++ || command -v g++ || true)"
[ -n "$cxx" ] || missing "a C++ compiler is missing"
command -v python3 > /dev/null || missing "python3 is missing"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

build() { "$cxx" -std=c++17 -O2 -Wall -Wextra -Werror -x c++ "$1" -o "$2"; }

build "$src" "$work/confine"
abi="$("$work/confine" --probe)"
[ "$abi" -ge 1 ] || missing "this kernel offers no Landlock"
echo "Landlock ABI $abi"

# A home of its own: a secret, a writable place, a read-only place, and what
# the web process profile reads (a font) and writes (fontconfig's cache and
# GStreamer's registry).
h="$work/home"
mkdir -p "$h/secret" "$h/out" "$h/ro" "$h/bundle/bin" "$h/.local/share/fonts" \
  "$h/.cache/fontconfig" "$h/.cache/gstreamer-1.0"
echo secret > "$h/secret/key"
echo font > "$h/.local/share/fonts/a.ttf"
echo bundled > "$h/bundle/data"
echo shared > "$h/ro/data"
printf '#!/bin/sh\necho ran\n' > "$h/bundle/bin/tool"
chmod +x "$h/bundle/bin/tool"

# -u: the port line is read from the log while the server runs.
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$work" > "$work/http.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
port=''
for _ in $(seq 50); do
  port="$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$work/http.log" | head -1)"
  [ -n "$port" ] && break
  sleep 0.1
done
[ -n "$port" ] || { echo "confine check: the local server did not start" >&2; exit 1; }

probe="$work/probe.py"
cat > "$probe" <<'EOF'
import errno, fcntl, os, socket, sys, termios, threading
what, arg = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else ''
def ok(fn):
    try:
        fn()
        return 'yes'
    except OSError as e:
        return 'no:' + errno.errorcode.get(e.errno, str(e.errno))
if what == 'read':
    print(ok(lambda: open(arg).read()))
elif what == 'write':
    print(ok(lambda: open(os.path.join(arg, 'new'), 'w').write('x')))
elif what == 'tcp':
    print(ok(lambda: socket.create_connection(('127.0.0.1', int(arg)), timeout=2).close()))
elif what == 'unshare':
    # libc's, as os.unshare is Python 3.12's and Ubuntu 22.04 has 3.10.
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    def unshare():
        if libc.unshare(0x10000000) != 0:  # CLONE_NEWUSER
            e = ctypes.get_errno()
            raise OSError(e, os.strerror(e))
    print(ok(unshare))
elif what == 'tiocsti':
    fd = os.open('/dev/null', os.O_RDWR)
    print(ok(lambda: fcntl.ioctl(fd, termios.TIOCSTI, b'x')))
elif what == 'thread':
    t = threading.Thread(target=lambda: None); t.start(); t.join(); print('yes')
EOF
# Read by the shell, passed as text: the confined program may not read the
# work directory it is in.
probe_src="$(cat "$probe")"

# Each expectation: a name, the outcome it wants, and the command line.
failures=0
expect() {
  local name="$1" want="$2" bin="$3"; shift 3
  local got
  got="$(HOME="$h" XDG_CONFIG_HOME= XDG_DATA_HOME= XDG_CACHE_HOME= \
    GST_REGISTRY= GST_REGISTRY_1_0= "$bin" "$@" 2> "$work/stderr" | tail -1)" || got="exit:$?"
  case "$got" in
    "$want"*) ;;
    *) echo "  $name: wanted $want, got $got ($(tail -1 "$work/stderr"))"; failures=$((failures + 1)) ;;
  esac
}

run_checks() {
  local bin="$1"
  failures=0
  expect "system files are readable" yes "$bin" -- python3 -c "$probe_src" read /etc/hostname
  expect "a home directory's file is not" no:EACCES "$bin" -- python3 -c "$probe_src" read "$h/secret/key"
  expect "a --read place is readable" yes "$bin" --read "$h/ro" -- python3 -c "$probe_src" read "$h/ro/data"
  expect "outside --read stays closed" no:EACCES "$bin" --read "$h/ro" -- python3 -c "$probe_src" read "$h/secret/key"
  expect "a --write place is writable" yes "$bin" --write "$h/out" -- python3 -c "$probe_src" write "$h/out"
  expect "a --read place is not writable" no:EACCES "$bin" --read "$h/ro" -- python3 -c "$probe_src" write "$h/ro"
  expect "a --exec place runs" ran "$bin" --exec "$h/bundle" -- "$h/bundle/bin/tool"
  expect "a --read place does not run" exit: "$bin" --read "$h/bundle" -- "$h/bundle/bin/tool"
  expect "TCP is open by default" yes "$bin" -- python3 -c "$probe_src" tcp "$port"
  if [ "$abi" -ge 4 ]; then
    expect "--no-tcp closes TCP" no:EACCES "$bin" --no-tcp -- python3 -c "$probe_src" tcp "$port"
  fi
  expect "no namespace" no:EPERM "$bin" -- python3 -c "$probe_src" unshare
  expect "threads still start" yes "$bin" -- python3 -c "$probe_src" thread
  expect "no typing into a terminal" no:EPERM "$bin" -- python3 -c "$probe_src" tiocsti
  export WEBSPACE_WPE_ROOT="$h/bundle"
  expect "web process: the bundle is readable" yes "$bin" --profile web-process -- python3 -c "$probe_src" read "$h/bundle/data"
  expect "web process: fonts are readable" yes "$bin" --profile web-process -- python3 -c "$probe_src" read "$h/.local/share/fonts/a.ttf"
  expect "web process: fontconfig's cache is writable" yes "$bin" --profile web-process -- python3 -c "$probe_src" write "$h/.cache/fontconfig"
  expect "web process: GStreamer's registry is writable" yes "$bin" --profile web-process -- python3 -c "$probe_src" write "$h/.cache/gstreamer-1.0"
  expect "web process: the rest of home is not" no:EACCES "$bin" --profile web-process -- python3 -c "$probe_src" read "$h/secret/key"
  if [ "$abi" -ge 4 ]; then
    expect "web process: no TCP" no:EACCES "$bin" --profile web-process -- python3 -c "$probe_src" tcp "$port"
  fi
  unset WEBSPACE_WPE_ROOT
}

run_checks "$work/confine"
if [ "$failures" -ne 0 ]; then
  echo "confine check: $failures expectation(s) failed" >&2
  exit 1
fi
echo "webspace-confine holds every expectation"

# Planted mistakes: each a copy of the source with one fact moved, and each
# must fail an expectation above.
plant() {
  local name="$1" from="$2" to="$3"
  local copy="$work/mutant.cc"
  python3 - "$src" "$copy" "$from" "$to" <<'EOF'
import sys
text = open(sys.argv[1]).read()
if text.count(sys.argv[3]) != 1:
    sys.exit('the planted mistake no longer matches the source: ' + sys.argv[3])
open(sys.argv[2], 'w').write(text.replace(sys.argv[3], sys.argv[4]))
EOF
  build "$copy" "$work/mutant"
  run_checks "$work/mutant" > /dev/null
  if [ "$failures" -eq 0 ]; then
    echo "confine check: the planted mistake '$name' was not caught" >&2
    exit 1
  fi
  echo "caught: $name"
}

# Planted where the machine itself lets an unconfined program make a
# namespace, the only place the helper's refusal is the one that holds.
unreached=0
plant_where_namespaces_open() {
  if [ "$(python3 -c "$probe_src" unshare)" != yes ]; then
    if [ "${WEBSPACE_CONFINE_PLANTS:-}" = all ]; then
      echo "confine check: this machine refuses namespaces itself, so '$1' cannot be caught here" >&2
      exit 1
    fi
    echo "not reachable here (this machine refuses namespaces itself): $1"
    unreached=$((unreached + 1))
    return
  fi
  plant "$@"
}

plant "the system set takes in the whole tree" '{"/usr", "/lib",' '{"/", "/usr", "/lib",'
plant "--no-tcp is not applied" 'if (policy.noTcp) attr' 'if (false && policy.noTcp) attr'
plant_where_namespaces_open "unshare is let through" '{__NR_unshare, EPERM},' ''
plant "TIOCSTI is let through" 'jump(BPF_JMP | BPF_JEQ | BPF_K, TIOCSTI, 2, 0);' 'jump(BPF_JMP | BPF_JEQ | BPF_K, 0xffff, 2, 0);'
plant "a write place loses its writes" 'add(p, registry ? parentOf(registry) : cache + "/gstreamer-1.0", kWrite);' 'add(p, registry ? parentOf(registry) : cache + "/gstreamer-1.0", kRead);'
plant "the web process keeps TCP" 'p.noTcp = !env("WEBKIT_INSPECTOR_SERVER")' 'p.noTcp = false && !env("WEBKIT_INSPECTOR_SERVER")'
if [ "$unreached" -eq 0 ]; then
  echo "every planted mistake was caught"
else
  echo "every planted mistake this machine reaches was caught; $unreached not reachable here"
fi

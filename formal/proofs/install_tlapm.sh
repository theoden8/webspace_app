#!/usr/bin/env bash
# Install tlapm with the z3 the proofs are checked under, into
# ${TLAPM_HOME:-$HOME}/tlapm (then: export PATH="$HOME/tlapm/bin:$PATH").
#
# Upstream publishes one prebuilt tlapm, the 1.6.0-pre tarball, rebuilt in
# place on every commit to its main branch, so its URL pins nothing. Its
# bundled z3 moved from 4.8.9 to a 5.x build that times out on obligations
# 4.8.9 proves in seconds. So the tarball's z3 is replaced by z3 4.8.9 from
# z3's own release, which never changes and is checked by its sha256 here;
# check_proofs.sh refuses any other z3.
#
# Use the tarball, not the 1.5.0 `-inst.bin` installer: that installer compiles
# Isabelle/Pure with its bundled Poly/ML 5.4.0, which aborts on current Linux
# ("scanaddrs.cpp:107: Assertion `val.IsDataPtr()' failed", tlaplus/tlapm#88).
# The tarball ships prebuilt Isabelle heaps, so nothing is compiled on install.
set -euo pipefail

Z3=z3-4.8.9
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    tarball=tlapm-1.6.0-pre-x86_64-linux-gnu.tar.gz
    z3=$Z3-x64-ubuntu-16.04
    z3_sha=42f1644d79596718bf56944365900df8ef261c3150dddbb7687b5d3797d55c2d
    ;;
  # z3 4.8.9 has no arm64 build; Apple silicon runs the x64 one under Rosetta.
  Darwin-*)
    tarball=tlapm-1.6.0-pre-arm64-darwin.tar.gz
    z3=$Z3-x64-osx-10.14.6
    z3_sha=5fdbec33ca4a2ef8169553b6a4f41d9c05d5e9d5ef56c400c28dafb007f0e768
    ;;
  *) echo "no prebuilt tlapm for $(uname -s) $(uname -m)" >&2; exit 2 ;;
esac

dest="${TLAPM_HOME:-$HOME}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL -o "$work/tlapm.tar.gz" \
  "https://github.com/tlaplus/tlapm/releases/download/1.6.0-pre/$tarball"
curl -fsSL -o "$work/z3.zip" \
  "https://github.com/Z3Prover/z3/releases/download/$Z3/$z3.zip"
if command -v sha256sum >/dev/null 2>&1; then got="$(sha256sum "$work/z3.zip")"
else got="$(shasum -a 256 "$work/z3.zip")"; fi
if [ "${got%% *}" != "$z3_sha" ]; then
  echo "$z3.zip: sha256 ${got%% *}, expected $z3_sha" >&2
  exit 1
fi
mkdir -p "$dest"
rm -rf "${dest:?}/tlapm"
tar -xzf "$work/tlapm.tar.gz" -C "$dest"
unzip -p "$work/z3.zip" "$z3/bin/z3" >"$dest/tlapm/lib/tlapm/backends/bin/z3"
chmod 755 "$dest/tlapm/lib/tlapm/backends/bin/z3"
echo "tlapm $("$dest/tlapm/bin/tlapm" --version), $("$dest/tlapm/lib/tlapm/backends/bin/z3" --version)"
echo "installed: export PATH=\"$dest/tlapm/bin:\$PATH\""

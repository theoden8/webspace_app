#!/usr/bin/env bash
# Builds OpenSSL's two libraries, static, from its source tree into
# <prefix> for linux/tor_build.sh to link into tor (TOR-028). linux/tor.cmake
# runs it. An OpenSSL from 3.5 gives tor's relay links the hybrid
# X25519MLKEM768 group; the build machines' own OpenSSL (Ubuntu 22.04's 3.0,
# under the snap and the AppImage) has none. Only the libraries, their
# headers and OpenSSL's licence: no program, test, manual or engine.
set -euo pipefail

src="${1:?usage: openssl_build.sh <openssl source tree> <prefix>}"
prefix="${2:?usage: openssl_build.sh <openssl source tree> <prefix>}"

export PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset LD_LIBRARY_PATH PKG_CONFIG_PATH CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

cd "$src"
# tor never reads OpenSSL's configuration or CA store: its relays are
# authenticated by their own keys. --openssldir names a directory the app
# never ships, so no file there is read on the user's machine either.
./Configure \
  --prefix="$prefix" \
  --libdir=lib \
  --openssldir="$prefix/ssl" \
  no-shared \
  no-module \
  no-dso \
  no-engine \
  no-apps \
  no-docs \
  no-tests \
  no-legacy \
  no-ui-console
make -j"$(nproc)" build_libs
rm -rf "$prefix"
make install_dev
install -m 644 LICENSE.txt "$prefix/LICENSE.txt"

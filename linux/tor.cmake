# The built-in Tor on Linux (TOR-027): tor built from the Tor Project's
# signed source release by linux/tor_build.sh, as a client alone, with each
# shared library it links that a base system may lack and a notice for each,
# installed beside the executable at lib/tor/, where the app looks first
# (lib/services/managed_tor_io.dart). Every package made from the bundle
# directory (the native tarball, the snap, the flatpak) carries it.
#
# Beside it, lyrebird, which runs obfs4, meek_lite, webtunnel and snowflake
# for tor's bridges (TOR-016): go/iptproxy/build.sh builds lyrebird's own
# program from the tree it prepares for the Apple builds, less its GPL parts
# (LICENSE-001), at the pins it keeps, and lays it out at
# pluggable_transports/lyrebird with its notice in docs/. It needs a go
# command, any release from 1.21 on, which fetches the one
# go/iptproxy/.go-version names, and the network. WEBSPACE_LYREBIRD=none
# (environment) builds without, as a build with no go does; the app then runs
# a transport the machine has.
#
# tor links a static OpenSSL built beside it from OpenSSL's signed source
# release (linux/openssl_build.sh), never the build machine's: the snap and
# the AppImage build on Ubuntu 22.04, whose OpenSSL 3.0 has no ML-KEM, and
# from OpenSSL 3.5 tor's relay links offer the hybrid X25519MLKEM768 group
# (TOR-028). Its licence ships as docs/openssl.txt.
#
# Never tor's GeoIP tables (LICENSE-002): the app downloads one on the
# device when a site pins an exit country (TOR-014). The build installs only
# what tor_build.sh lays out, which takes tor's program and licence alone
# from the source tree, and what build.sh lays out for lyrebird.
#
# WEBSPACE_TOR_SOURCE and WEBSPACE_OPENSSL_SOURCE (environment) name the
# source tarballs for a build with no network, as flatpak-builder runs, which
# lists each as a source with the same checksum; WEBSPACE_TOR_SOURCE=none
# builds without either, and the app then runs a tor the
# machine has, or offers no Tor. A cross build is one without: tor is built
# for the machine that builds it.
#
# To bump: pick a release under
# https://archive.torproject.org/tor-package-archive/, check its
# `.sha256sum` against the `.sha256sum.asc` signatures of the tor release
# signing keys, and copy the tarball's SHA-256 here. OpenSSL likewise: a 3.5
# or later release under https://github.com/openssl/openssl/releases, its
# `.asc` checked against the OpenSSL key in
# https://openssl-library.org/source/pubkeys.asc.

set(TOR_VERSION "0.4.9.17")
set(TOR_SOURCE_SHA256
  "ff372c41ee7013557fe5b7acd96c909950b27a7959c59fcb87c02591682fabe2")
set(OPENSSL_VERSION "3.5.10")
set(OPENSSL_SOURCE_SHA256
  "809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03")
set(_WEBSPACE_TOR_BUILD "${CMAKE_CURRENT_LIST_DIR}/tor_build.sh")
set(_WEBSPACE_OPENSSL_BUILD "${CMAKE_CURRENT_LIST_DIR}/openssl_build.sh")
set(_WEBSPACE_IPTPROXY_BUILD "${CMAKE_CURRENT_LIST_DIR}/../go/iptproxy/build.sh")

# Builds tor for a build targeting ${TOR_TARGET_ARCH} (x64, arm64), keeping
# the downloaded sources (tor's, OpenSSL's) in ${TOR_DOWNLOAD_DIR}, and lyrebird into
# ${LYREBIRD_DIR}, and installs both into ${TOR_INSTALL_DIR}.
function(webspace_build_tor TOR_TARGET_ARCH TOR_DOWNLOAD_DIR LYREBIRD_DIR TOR_INSTALL_DIR)
  set(source "$ENV{WEBSPACE_TOR_SOURCE}")
  if(source STREQUAL "none")
    message(STATUS "Tor: WEBSPACE_TOR_SOURCE=none, building without tor or lyrebird")
    return()
  endif()
  if(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(host_arch "arm64")
  else()
    set(host_arch "x64")
  endif()
  if(NOT TOR_TARGET_ARCH STREQUAL host_arch)
    message(STATUS
      "Tor: a ${TOR_TARGET_ARCH} build on ${host_arch}; building without "
      "tor or lyrebird, so the app runs those the machine has")
    return()
  endif()
  if(source STREQUAL "")
    set(source
      "https://archive.torproject.org/tor-package-archive/tor-${TOR_VERSION}.tar.gz")
  endif()
  set(openssl_source "$ENV{WEBSPACE_OPENSSL_SOURCE}")
  if(openssl_source STREQUAL "")
    set(openssl_source
      "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz")
  endif()

  include(ExternalProject)
  set(out "${CMAKE_BINARY_DIR}/tor/out")
  set(openssl "${CMAKE_BINARY_DIR}/openssl/out")
  set(extract_timestamp)
  if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.24)
    set(extract_timestamp DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  endif()
  ExternalProject_Add(webspace_openssl
    URL "${openssl_source}"
    URL_HASH SHA256=${OPENSSL_SOURCE_SHA256}
    TLS_VERIFY ON
    DOWNLOAD_DIR "${TOR_DOWNLOAD_DIR}"
    ${extract_timestamp}
    PREFIX "${CMAKE_BINARY_DIR}/openssl"
    BUILD_IN_SOURCE TRUE
    CONFIGURE_COMMAND ""
    BUILD_COMMAND bash "${_WEBSPACE_OPENSSL_BUILD}" <SOURCE_DIR> "${openssl}"
    INSTALL_COMMAND ""
    BUILD_BYPRODUCTS "${openssl}/lib/libssl.a" "${openssl}/lib/libcrypto.a")
  ExternalProject_Add(webspace_tor
    DEPENDS webspace_openssl
    URL "${source}"
    URL_HASH SHA256=${TOR_SOURCE_SHA256}
    TLS_VERIFY ON
    DOWNLOAD_DIR "${TOR_DOWNLOAD_DIR}"
    ${extract_timestamp}
    PREFIX "${CMAKE_BINARY_DIR}/tor"
    BUILD_IN_SOURCE TRUE
    CONFIGURE_COMMAND ""
    BUILD_COMMAND bash "${_WEBSPACE_TOR_BUILD}" <SOURCE_DIR> "${out}" "${openssl}"
    INSTALL_COMMAND ""
    BUILD_BYPRODUCTS "${out}/tor")
  install(DIRECTORY "${out}/"
    DESTINATION "${TOR_INSTALL_DIR}"
    USE_SOURCE_PERMISSIONS
    COMPONENT Runtime)
  message(STATUS
    "Tor: building tor ${TOR_VERSION} from source, on OpenSSL ${OPENSSL_VERSION}")
  _webspace_build_lyrebird("${LYREBIRD_DIR}" "${TOR_INSTALL_DIR}")
endfunction()

# lyrebird, laid out in ${LYREBIRD_DIR}, into ${TOR_INSTALL_DIR} beside the
# tor it runs for. build.sh decides whether it is current, from the inputs it
# keeps; it runs on every build so a changed pin or patch rebuilds it.
function(_webspace_build_lyrebird LYREBIRD_DIR TOR_INSTALL_DIR)
  if("$ENV{WEBSPACE_LYREBIRD}" STREQUAL "none")
    message(STATUS "Tor: WEBSPACE_LYREBIRD=none, building without lyrebird")
    return()
  endif()
  find_program(WEBSPACE_GO go)
  if(NOT WEBSPACE_GO)
    message(STATUS
      "Tor: no go found; building without lyrebird, so the app runs a "
      "transport the machine has")
    return()
  endif()
  get_filename_component(go_dir "${WEBSPACE_GO}" DIRECTORY)
  set(out "${LYREBIRD_DIR}")
  add_custom_target(webspace_lyrebird ALL
    COMMAND sh -c "PATH=\"$0:$PATH\" exec sh \"$1\" lyrebird \"$2\""
      "${go_dir}" "${_WEBSPACE_IPTPROXY_BUILD}" "${out}"
    BYPRODUCTS "${out}/pluggable_transports/lyrebird" "${out}/docs/lyrebird.txt"
    VERBATIM)
  install(DIRECTORY "${out}/"
    DESTINATION "${TOR_INSTALL_DIR}"
    USE_SOURCE_PERMISSIONS
    COMPONENT Runtime)
  message(STATUS "Tor: building lyrebird with ${WEBSPACE_GO}")
endfunction()

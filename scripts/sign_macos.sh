#!/usr/bin/env bash
# Sign a built macOS .app for one of the three ways it leaves this repo.
#
#   adhoc  local/CI artifact: re-sign with an entitlement set an ad-hoc
#          signature can actually back
#   devid  Developer ID + hardened runtime, notarized and stapled -> .zip
#          and .dmg, from the direct flavor's build (--flavor direct)
#   mas    Apple Distribution + provisioning profiles -> .pkg for App Store
#          Connect
#
# Why this exists rather than Xcode signing settings: the committed
# entitlements name their groups as $(AppIdentifierPrefix)…, which only
# resolves when the build has a DEVELOPMENT_TEAM. CI has no certificate, so it
# builds with an empty team and an ad-hoc signature, and taskgated SIGKILLs
# that combination at launch as "Code Signature Invalid" — the artifact is
# unlaunchable on any machine. Signing after the build lets one unsigned build
# serve all three paths, and keeps the release identity out of the project
# file.
#
# Usage: scripts/sign_macos.sh <adhoc|devid|mas> [--build] [path-to-.app]
#
#   --build  run the mode's flutter build first
#
# A release machine keeps its paths in macos/Runner/Configs/Signing.local.env
# (gitignored), read when present; a variable set in the environment wins:
#   DEVID_APP_PROFILE, DEVID_EXT_PROFILE  devid's two .provisionprofile files
#   MAS_APP_PROFILE, MAS_EXT_PROFILE      mas's two .provisionprofile files
#   NOTARY_PROFILE                        as below
#
# Environment:
#   WEBSPACE_TEAM_ID            team the entitlements are prefixed with
#   MACOS_SIGN_IDENTITY         codesign identity (defaults per mode)
#   MACOS_INSTALLER_IDENTITY    mas: productbuild identity
#   MACOS_PROVISION_PROFILE     mas, devid: .provisionprofile for the app
#   MACOS_EXT_PROVISION_PROFILE mas, devid: .provisionprofile for the share
#                               extension (Mac App Store type for mas,
#                               Developer ID for devid)
#   NOTARY_PROFILE              devid: notarytool keychain profile name
#   NOTARY_KEY/_ID/_ISSUER      devid: App Store Connect API key instead
#
# See docs/releasing-macos.md.

set -euo pipefail

MODE="${1:-}"
[[ $# -gt 0 ]] && shift
BUILD_FIRST=0
APP_ARG=""
for arg in ${1+"$@"}; do
  case "$arg" in
    --build) BUILD_FIRST=1 ;;
    *) APP_ARG="$arg" ;;
  esac
done
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# A Developer ID download is the direct flavor (WEBEXT-019); the others are
# the flavorless build an App Store one is.
case "$MODE" in
  devid) PRODUCTS=Release-direct BUILD="fvm flutter build macos --release --flavor direct" ;;
  *) PRODUCTS=Release BUILD="fvm flutter build macos --release" ;;
esac

LOCAL_ENV="$REPO_ROOT/macos/Runner/Configs/Signing.local.env"
if [[ -f "$LOCAL_ENV" ]]; then
  ENV_NOTARY_PROFILE="${NOTARY_PROFILE:-}"
  # shellcheck source=/dev/null
  source "$LOCAL_ENV"
  NOTARY_PROFILE="${ENV_NOTARY_PROFILE:-${NOTARY_PROFILE:-}}"
fi
case "$MODE" in
  devid)
    MACOS_PROVISION_PROFILE="${MACOS_PROVISION_PROFILE:-${DEVID_APP_PROFILE:-}}"
    MACOS_EXT_PROVISION_PROFILE="${MACOS_EXT_PROVISION_PROFILE:-${DEVID_EXT_PROFILE:-}}"
    ;;
  mas)
    MACOS_PROVISION_PROFILE="${MACOS_PROVISION_PROFILE:-${MAS_APP_PROFILE:-}}"
    MACOS_EXT_PROVISION_PROFILE="${MACOS_EXT_PROVISION_PROFILE:-${MAS_EXT_PROFILE:-}}"
    ;;
esac

TEAM_ID="${WEBSPACE_TEAM_ID:-7NGC2P87LM}"
APP_ENTITLEMENTS="$REPO_ROOT/macos/Runner/Release.entitlements"
EXT_ENTITLEMENTS="$REPO_ROOT/macos/ShareExtension/ShareExtension.entitlements"

usage() {
  awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$0" >&2
  exit 2
}

case "$MODE" in
  adhoc|devid|mas) ;;
  *) usage ;;
esac

[[ "$(uname -s)" == "Darwin" ]] || { echo "ERROR: macOS only." >&2; exit 2; }
if [[ "$BUILD_FIRST" == 1 ]]; then
  (cd "$REPO_ROOT" && $BUILD)
fi
DEFAULT_APP=$(ls -d "$REPO_ROOT"/build/macos/Build/Products/"$PRODUCTS"/*.app 2>/dev/null | head -1 || true)
APP="${APP_ARG:-$DEFAULT_APP}"
[[ -n "$APP" && -d "$APP" ]] || {
  echo "ERROR: no .app at '${APP:-<none>}'. Run: $BUILD" >&2
  exit 2
}

# The search of addons.mozilla.org is compiled in only with the direct flavor
# (WEBEXT-019), and App Review rejects it: a store build must not carry it.
SNAPSHOT="$APP/Contents/Frameworks/App.framework/App"
case "$MODE" in
  mas) "$REPO_ROOT/scripts/check_extension_search.sh" absent "$SNAPSHOT" ;;
  devid)
    "$REPO_ROOT/scripts/check_extension_search.sh" present "$SNAPSHOT" ||
      echo "Note: this Developer ID build has no extension search." >&2
    ;;
  adhoc) ;;
esac
# WebKit's block reports name a WebKit method Apple does not publish, which
# the direct flavor alone compiles in (CB-023).
if [[ "$MODE" == mas ]]; then
  "$REPO_ROOT/scripts/check_webkit_block_reports.sh" absent "$APP"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

plist_keys() {
  plutil -convert xml1 -o - "$1" |
    sed -n 's|.*<key>\(.*\)</key>.*|\1|p' | sort -u
}

plist_delete() {
  /usr/libexec/PlistBuddy -c "Delete :$2" "$1" 2>/dev/null || true
}

# Sign with what the build embedded, not with the committed file: the build
# resolves $(AppIdentifierPrefix) from DEVELOPMENT_TEAM, adds what the project
# generates from ENABLE_* build settings (network.client), and adds what the
# provisioning profile carries (application-identifier, team-identifier). The
# file alone has none of those, and a sandboxed browser signed without
# network.client loads nothing and reports nothing.
materialize_entitlements() {
  local bundle="$1" src="$2" out="$3"
  codesign -d --entitlements :- "$bundle" 2>/dev/null | sed -n '/<?xml/,$p' > "$out" || true
  if [[ ! -s "$out" ]]; then
    sed "s/[$](AppIdentifierPrefix)/${TEAM_ID}./g" "$src" > "$out"
  fi
  # Xcode grants this whenever it signs for development. A distribution build
  # that keeps it is rejected by notarization and by App Store Connect.
  plist_delete "$out" com.apple.security.get-task-allow
  if [[ "$MODE" == "adhoc" ]]; then
    # An ad-hoc signature cannot back a team-scoped group, and the launch
    # failure it causes is a SIGKILL with no dialog.
    plist_delete "$out" com.apple.security.application-groups
    plist_delete "$out" keychain-access-groups
  fi
  assert_grants_present "$src" "$out"
}

# The other direction: a capability the file declares but the build never
# granted (an ENABLE_* setting left at NO) would be signed away here.
assert_grants_present() {
  local src="$1" out="$2" missing
  missing=$(comm -23 <(plist_keys "$src") <(plist_keys "$out") || true)
  if [[ "$MODE" == "adhoc" ]]; then
    missing=$(printf '%s\n' "$missing" |
      grep -v -e '^com.apple.security.application-groups$' -e '^keychain-access-groups$' || true)
  fi
  [[ -z "${missing//[[:space:]]/}" ]] && return 0
  echo "ERROR: $src declares entitlements the built bundle does not carry:" >&2
  printf '%s\n' "$missing" | sed '/^$/d; s/^/  /' >&2
  echo "The file and the ENABLE_* build settings have to agree (PLATFORM-006)." >&2
  exit 1
}

sign_one() {
  local target="$1" entitlements="${2:-}"
  local args=(--force --sign "$IDENTITY" --timestamp)
  [[ "$MODE" == "adhoc" ]] && args=(--force --sign -)
  [[ "$MODE" == "devid" ]] && args+=(--options runtime)
  [[ -n "$entitlements" ]] && args+=(--entitlements "$entitlements")
  codesign "${args[@]}" "$target"
}

notarize() {
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
  else
    : "${NOTARY_KEY:?set NOTARY_PROFILE, or NOTARY_KEY/NOTARY_KEY_ID/NOTARY_ISSUER}"
    xcrun notarytool submit "$1" \
      --key "$NOTARY_KEY" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}" --wait
  fi
}

case "$MODE" in
  adhoc) IDENTITY="-" ;;
  devid) IDENTITY="${MACOS_SIGN_IDENTITY:-Developer ID Application}" ;;
  mas)   IDENTITY="${MACOS_SIGN_IDENTITY:-Apple Distribution}" ;;
esac

# The keychain group and application identifier are restricted entitlements:
# macOS launches the app only when its embedded profile grants them to the
# signing certificate, and the development profile the build embedded names
# only the Apple Development one ("Launchd job spawn failed").
if [[ "$MODE" != "adhoc" ]]; then
  KEY="$(printf %s "$MODE" | tr '[:lower:]' '[:upper:]')"
  : "${MACOS_PROVISION_PROFILE:?set ${KEY}_APP_PROFILE in $LOCAL_ENV, or MACOS_PROVISION_PROFILE, to the app .provisionprofile}"
  : "${MACOS_EXT_PROVISION_PROFILE:?set ${KEY}_EXT_PROFILE in $LOCAL_ENV, or MACOS_EXT_PROVISION_PROFILE, to the share extension .provisionprofile}"
  for profile in "$MACOS_PROVISION_PROFILE" "$MACOS_EXT_PROVISION_PROFILE"; do
    security cms -D -i "$profile" > "$WORK/profile.plist"
    if /usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "$WORK/profile.plist" >/dev/null 2>&1; then
      echo "ERROR: $profile lists devices: it is a development profile." >&2
      echo "See docs/releasing-macos.md for the profiles $MODE takes." >&2
      exit 1
    fi
  done
  if [[ "$MODE" == "mas" ]]; then
    # ITSAppUsesNonExemptEncryption without its matching compliance code is
    # rejected by App Store Connect at upload, after the build (EXPORT-001).
    "$REPO_ROOT/scripts/check_export_compliance.sh" "$REPO_ROOT/macos/Runner/Info.plist"
  fi
  cp -f "$MACOS_PROVISION_PROFILE" "$APP/Contents/embedded.provisionprofile"
fi

materialize_entitlements "$APP" "$APP_ENTITLEMENTS" "$WORK/app.entitlements"

# Nested code first: a signature over a bundle whose contents change
# afterwards is invalid, and codesign will not tell you until launch.
while IFS= read -r -d '' nested; do
  sign_one "$nested"
done < <(find "$APP/Contents/Frameworks" -depth \( -name '*.framework' -o -name '*.dylib' \) -print0 2>/dev/null)

while IFS= read -r -d '' appex; do
  [[ "$MODE" != "adhoc" ]] && cp -f "$MACOS_EXT_PROVISION_PROFILE" "$appex/Contents/embedded.provisionprofile"
  materialize_entitlements "$appex" "$EXT_ENTITLEMENTS" "$WORK/ext.entitlements"
  sign_one "$appex" "$WORK/ext.entitlements"
done < <(find "$APP/Contents/PlugIns" -maxdepth 1 -name '*.appex' -print0 2>/dev/null)

sign_one "$APP" "$WORK/app.entitlements"
codesign --verify --deep --strict --verbose=2 "$APP"

OUT_DIR="$REPO_ROOT/build/macos"
mkdir -p "$OUT_DIR"
BASE="$(basename "$APP" .app)"

case "$MODE" in
  adhoc)
    cat <<'MSG'
Ad-hoc signed. This artifact launches, but it is not a distributable build:
no team means flutter_secure_storage fails (-34018), so cookies and proxy
credentials do not persist, and the share extension's app group is gone.
Gatekeeper still quarantines it on download. See docs/releasing-macos.md.
MSG
    ;;
  devid)
    ZIP="$OUT_DIR/$BASE-macos.zip"
    ditto -c -k --keepParent "$APP" "$ZIP"
    notarize "$ZIP"
    xcrun stapler staple "$APP"
    # The notarized ticket is stapled to the .app, so the zip has to be made
    # again from the stapled bundle.
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    spctl --assess --type exec --verbose=2 "$APP"

    # The image is built from the stapled app, so an app copied out of it
    # opens offline too; the image is what a user downloads, so it is
    # signed, notarized and stapled as well.
    DMG="$OUT_DIR/$BASE-macos.dmg"
    mkdir "$WORK/dmg"
    ditto "$APP" "$WORK/dmg/$(basename "$APP")"
    ln -s /Applications "$WORK/dmg/Applications"
    hdiutil create -volname "$BASE" -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO -ov "$DMG"
    codesign --sign "$IDENTITY" --timestamp "$DMG"
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
    echo "Notarized and stapled: $ZIP $DMG"
    ;;
  mas)
    PKG="$OUT_DIR/$BASE-macos.pkg"
    productbuild --component "$APP" /Applications \
      --sign "${MACOS_INSTALLER_IDENTITY:-3rd Party Mac Developer Installer}" "$PKG"
    cat <<MSG
Signed for the Mac App Store: $PKG

Upload with either:
  xcrun altool --upload-app -f "$PKG" -t macos --apiKey <id> --apiIssuer <issuer>
  bundle exec fastlane deliver --platform osx --pkg "$PKG"
MSG
    ;;
esac

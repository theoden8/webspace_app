# Releasing

A release is one PR. It is squash-merged into master and the squash commit is
tagged `v<X.Y.Z>`. CI runs on that commit as it stands, so everything the tag
needs rides the PR. Signed macOS builds come after, from the tag:
[releasing-macos.md](releasing-macos.md).

## The version

`version: X.Y.Z+N` in `pubspec.yaml`, the only place it is written; Android,
iOS and macOS all read it from there.

- **X.Y.Z** is the maintainer's call. Ask which part moves (patch, minor,
  major) before bumping; do not infer it from the size of the changes.
- **N** is the last release's N plus one. It is the Android versionCode and
  it names the changelog.

## What the PR carries

| Item | Path | Fails without it |
|---|---|---|
| Version | `pubspec.yaml` | |
| Changelog | `fastlane/metadata/android/en-US/changelogs/<N>.txt` | `scripts/validate_fastlane_metadata.sh` (CI Build Android) |
| Backup fixtures | `test/fixtures/backup_compat/v<X.Y.Z>/` | `test/settings_backup_compat_test.dart` ("the version in pubspec.yaml has release fixtures") |

**Changelog.** What a user sees change since the last tag
(`git log --oneline v<last>..HEAD`), one short line each, under the three
headings the previous files use. Anything still behind an Experimental switch
or developer mode stays out, and so does the gate itself: users are not meant
to know developer mode exists, so a feature that leaves either gate is listed
as a new feature, nothing more. Refactors stay out too. At most 500 bytes (the
script checks it; F-Droid drops an oversize file silently).

**Backup fixtures.** What this release's own code exports, so every later
release proves it still imports it (BACKUP-012, BACKUP-014). The generator
checks out a commit, not the working tree, so commit the bump first:

```bash
git commit -m "Release X.Y.Z+N with changelog and backup compat fixtures" \
  pubspec.yaml fastlane/metadata/android/en-US/changelogs/N.txt
tool/backup_compat/generate.sh HEAD     # FLUTTER=..., DART=... override `fvm flutter`, `fvm dart`
git add test/fixtures/backup_compat/vX.Y.Z && git commit --amend --no-edit
```

It needs network for `pub get` and Node for `prefs_keys.js`. It takes `lib/`
from the commit and `superset.json` from the working tree.

A red compat or `test/js/prefs_key_history.test.js` run on the new fixture is
the gate doing its job: HEAD writes something it does not read back, or one of
the scanners missed a spelling. Fix the cause in its own commit before the
release commit and regenerate; never edit a fixture by hand.

`superset.json` needs no release-day pass: the compat test
"superset.json moves every pref and writes every site key" fails on the PR
that adds a pref or a site field without it.

## Before merging

- The `flutter_inappwebview` refs in `pubspec.yaml` name a tag of the fork,
  not a branch (`git ls-remote --tags https://github.com/theoden8/flutter_inappwebview`).
  A branch can move under a release that is already tagged.
- Rebase onto master last, then run `generate.sh HEAD` again and amend. A
  serializer change that landed on master after the first run would otherwise
  leave the tag with fixtures its own code did not write.
- `fvm flutter test test/settings_backup_compat_test.dart`,
  `node --test test/js/prefs_key_history.test.js` and
  `./scripts/validate_fastlane_metadata.sh` pass.
- A release that changes the chrome: a person runs the A11Y-013 checks for
  each accessibility label answered Yes, on each device it is answered for,
  and the declaration table in `openspec/specs/accessibility/spec.md` still
  matches App Store Connect.
- A Play release: the accessibility section of the build's pre-launch report
  is read and each warning on a common-task screen is fixed or recorded in
  A11Y-016 with why it stays; where nothing reached the test track,
  Accessibility Scanner over the common tasks on one device stands in.
- CI on the release PR is green, integration tiers and screenshot jobs
  included: a PR that moves the version line runs every job with its
  integration steps, ignoring any `[ci-only: ...]` marker, and its `screenshots`
  artifact (a folder per device: Android, iPhone, iPad, macOS, Linux, and the
  framed Android, iPhone and iPad sets) is the store set for this version.
  To retake only the screenshots, run Build and Test by hand with
  `screenshots_only`.

## The iOS upload

App Store Connect takes only a build made with the iOS SDK
`scripts/apple_sdk.sh` names as `ios_sdk_floor` (ITMS-90725); the SDK is the
one of the Xcode that archives, so update Xcode on the machine that uploads.
CI selects its Xcode by the same floor. Before uploading:

```bash
bash scripts/apple_sdk.sh check build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app
```

## Tagging

Squash-merge, then tag the squash commit on master and push the tag:

```bash
git fetch origin master
git tag vX.Y.Z <squash sha>
git push origin vX.Y.Z
```

The fixture directory and the tag share a name, so `generate.sh vX.Y.Z`
reproduces what the PR committed.

The tag also starts the Flatpak workflow. Its `webspace-flatpak` artifact
(`webspace-x86_64.flatpak`) goes on the GitHub release beside the APKs; users
install it with `flatpak install --user webspace-x86_64.flatpak`, which offers
to fetch the GNOME runtime from Flathub.

## The snap

The tag runs the Snap workflow, which builds the snap from
`snap/snapcraft.yaml` for amd64 and arm64, runs each once with a site
(`scripts/check_snap.sh`) and keeps them as the `webspace-snap-amd64` and
`webspace-snap-arm64` artifacts. Nothing in CI logs in to the Snap
Store (PLATFORM-012): the store steps are yours.

Once, register the name; the store reviews a new name before it is yours:

```bash
snapcraft login
snapcraft register webspace-app
```

Each release, upload the workflow's artifacts, or snaps built locally with
`snapcraft pack` (in LXD, or `--destructive-mode` on Ubuntu 22.04). Each
architecture's upload is a revision of its own:

```bash
snapcraft upload --release=edge webspace-app_X.Y.Z_amd64.snap
snapcraft upload --release=edge webspace-app_X.Y.Z_arm64.snap
snapcraft release webspace-app <revision> stable   # each one, once edge has been tried
```

The store reviews each upload, and one its automated checks flag waits for a
person. The `password-manager-service` plug never connects by itself; a user
without a Secret portal connects it with
`snap connect webspace-app:password-manager-service`.

## The AppImage

The tag's Snap workflow run also makes the AppImage's AppDir from what
snapcraft primed, packs it, runs it with a site, and keeps the AppDir, with
its build provenance, as the `webspace-appdir-amd64` and
`webspace-appdir-arm64` artifacts (PLATFORM-013). Signing and publishing are
yours, on your own machine; CI never holds the key.

It keeps no AppDir while `linux/appimage/licences_owed.tsv` lists a bundled
package LICENSE-001 does not yet let ship, and the script below refuses to
publish then too. Each row says what it waits on.

Once, make the release key and commit its public half. gpg asks for the
passphrase; back the key up as the script says. Every AppImage is signed by
this key from then on: AppImageUpdate takes an update only when the installed
copy's key signed it, so a new key strands every installed copy.

```bash
scripts/release_appimage.sh key
```

Each release, after the tag's Snap run has passed:

```bash
scripts/release_appimage.sh publish vX.Y.Z
```

It checks each AppDir was built by the Snap workflow from that tag, packs and
signs one AppImage per architecture with its `.zsync`, checks each signature
against `linux/appimage/signing_key.asc`, signs `SHA256SUMS`, shows you the
files, and uploads them to the tag's GitHub release once you answer `y`,
making the release from the build's changelog if there is none. Installed
copies update from the latest release. It needs `gh` signed in, `gpg`, `node`,
`curl`, `tar` and `zstd`.

`scripts/build_all.sh appimage` packs and signs the same way into
`build/release`, from a snap built on your machine or, with
`APPIMAGE_RUN=<run id>`, from a run's AppDirs, but checks no provenance and
uploads nothing: publish a release with the command above.

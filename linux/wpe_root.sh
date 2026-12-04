#!/usr/bin/env bash
# Applies linux/wpe_root.patch to WebKit's tree before its build, so a WebKit
# moved whole, its /usr tree under another directory, finds its helper
# processes, its injected bundle, its inspector resources, bwrap and
# xdg-dbus-proxy there when WEBSPACE_WPE_ROOT names that directory, and binds
# that directory into a web process's bubblewrap sandbox (PLATFORM-013,
# PLATFORM-015, the AppImage). Where WEBSPACE_WEB_PROCESS_CONFINE names
# webspace-confine, a process the sandbox would hold runs under it instead.
# Unset, as in the snap, WebKit reads the paths it was configured with, as
# before. A tree it already patched is left as it is. Prints what it changed,
# for the copyright file linux/install_notices.sh writes.
#
#   wpe_root.sh --src WEBKIT_TREE
set -euo pipefail

src=''
while [ $# -gt 0 ]; do
  case "$1" in
    --src) src=$2; shift 2 ;;
    *) echo "wpe_root.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
[ -n "$src" ] || { echo "wpe_root.sh: --src is required" >&2; exit 2; }

patch="$(cd "$(dirname "$0")" && pwd)/wpe_root.patch"
if ! git -C "$src" apply --reverse --check "$patch" 2>/dev/null; then
  git -C "$src" apply "$patch"
fi
grep -q 'WEBSPACE_WPE_ROOT' "$src/Source/WebKit/Shared/glib/ProcessExecutablePathGLib.cpp" \
  || { echo "wpe_root.sh: $patch did not reach the helper processes' lookup" >&2; exit 1; }
grep -q 'sandboxHelperPath(BWRAP_EXECUTABLE)' "$src/Source/WebKit/UIProcess/Launcher/glib/BubblewrapLauncher.cpp" \
  || { echo "wpe_root.sh: $patch did not reach bubblewrap's launch" >&2; exit 1; }
grep -q 'WEBSPACE_WEB_PROCESS_CONFINE' "$src/Source/WebKit/UIProcess/Launcher/glib/ProcessLauncherGLib.cpp" \
  || { echo "wpe_root.sh: $patch did not reach the process launcher" >&2; exit 1; }

# The LGPL (2.0 and 2.1, section 2(b)) asks a changed file to say it was
# changed and when: each file of WebKit's the patch changes whose header puts
# it under that licence carries a dated notice where it was changed.
while IFS= read -r file; do
  if head -40 "$src/$file" | grep -qE 'GNU (Lesser|Library) General Public'; then
    grep -qE 'Changed by WebSpace, [A-Z][a-z]+ [0-9]{4}:' "$src/$file" \
      || { echo "wpe_root.sh: $file is under the LGPL and $patch changes it without a dated notice" >&2; exit 1; }
  fi
done < <(sed -n 's|^+++ b/||p' "$patch")

echo "Source/WebKit/Shared/glib/ProcessExecutablePathGLib.cpp, Source/WebKit/UIProcess/API/glib/WebKitWebContext.cpp, Source/WTF/wtf/glib/GResources.cpp, Source/WTF/wtf/glib/Sandbox.h, Source/WTF/wtf/glib/Sandbox.cpp, Source/WebKit/UIProcess/Launcher/glib/XDGDBusProxy.cpp and Source/WebKit/UIProcess/Launcher/glib/BubblewrapLauncher.cpp look for the paths WebKit was configured with, bwrap and xdg-dbus-proxy among them, under the directory WEBSPACE_WPE_ROOT names, where it is set, and bind that directory into the bubblewrap sandbox; Source/WebKit/UIProcess/Launcher/glib/ProcessLauncherGLib.cpp runs every process but the network process under the program WEBSPACE_WEB_PROCESS_CONFINE names, where it is set; by linux/wpe_root.patch (wpe_root.patch beside this file)"

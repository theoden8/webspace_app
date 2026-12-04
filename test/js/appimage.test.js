// PLATFORM-013: the AppImage's pieces name what other files own, in shell and
// YAML that cannot import it: the application ID (linux/CMakeLists.txt), the
// variable WebKit reads its moved tree from (linux/wpe_root.patch), and the
// pinned tools. Each mistake here shows only hours into the Snap workflow.

const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { REPO, read } = require('./helpers/source');
const L = require('./helpers/licences');

const nativeId = read('linux/CMakeLists.txt').match(/^ {2}set\(APPLICATION_ID "([\w.]+)"\)$/m)?.[1];

test('PLATFORM-013 check_appimage.sh reads the application ID the build sets', () => {
  const script = 'scripts/check_appimage.sh';
  const expr = read(script).match(/^id="\$\(sed -n '([^']+)' "\$root\/linux\/CMakeLists\.txt"\)"$/m)?.[1];
  assert.ok(expr, `${script}: the sed reading APPLICATION_ID not found`);
  const id = execFileSync('sed', ['-n', expr, 'linux/CMakeLists.txt'], { cwd: REPO, encoding: 'utf8' });
  assert.equal(id.trim(), nativeId);
});

test('PLATFORM-013 AppRun names the moved WebKit by the variable the patch reads', () => {
  const patch = read('linux/wpe_root.patch');
  const added = patch.split('\n').filter((l) => l.startsWith('+') && !l.startsWith('+++'));
  const reads = new Set(added.flatMap((l) => [...l.matchAll(/g_getenv\("(\w+)"\)/g)].map((m) => m[1])));
  assert.deepEqual([...reads].sort(), ['WEBSPACE_WEB_PROCESS_CONFINE', 'WEBSPACE_WPE_ROOT'],
    'the patch reads the moved root and the confining program, nothing else');
  for (const configured of ['PKGLIBEXECDIR', 'PKGLIBDIR', 'PKGDATADIR']) {
    assert.ok(added.some((l) => l.includes(`g_strconcat(root, ${configured}`)),
      `the patch does not move ${configured} under the root`);
  }
  assert.match(read('linux/appimage/AppRun'), /^export WEBSPACE_WPE_ROOT="\$here"$/m);
});

test('PLATFORM-013 every tool that packs the AppImage is a fixed release download, pinned by its SHA-256', () => {
  const rows = L.rows(read('linux/appimage/tools.tsv'));
  assert.deepEqual(rows.map(([name]) => name).sort(),
    ['appimagetool-aarch64.AppImage', 'appimagetool-x86_64.AppImage', 'runtime-aarch64', 'runtime-x86_64']);
  for (const [name, url, sum] of rows) {
    assert.match(url, /^https:\/\/github\.com\/AppImage\/[\w-]+\/releases\/download\/[\w.]+\/[\w.-]+$/, `${name}: ${url}`);
    assert.doesNotMatch(url, /\/(continuous|latest)\//, `${name}: a tag that moves`);
    assert.ok(url.endsWith(`/${name}`), `${name} is fetched under another name`);
    assert.match(sum, /^[0-9a-f]{64}$/, `${name}: no SHA-256`);
  }
});

test('PLATFORM-013 the Snap workflow keeps no AppDir while a bundled package is owed', () => {
  const workflow = read('.github/workflows/snap.yml');
  assert.match(workflow, /node tool\/check_bundle_licences\.js AppDir --owed linux\/appimage\/licences_owed\.tsv/);
  for (const step of ['Keep the AppDir for the release', "Attest the AppDir's provenance", 'Upload the AppDir']) {
    const at = workflow.indexOf(`- name: ${step}`);
    assert.ok(at >= 0, `no step ${step}`);
    assert.match(workflow.slice(at, workflow.indexOf('\n      - name:', at + 1)),
      /if: steps\.appimage-licences\.outputs\.clear == 'true'/, `${step} runs while packages are owed`);
  }
  assert.match(workflow, /node tool\/check_bundle_licences\.js --count-owed linux\/appimage\/licences_owed\.tsv/,
    'the workflow counts the owed list some way the gate does not');
  assert.match(read('scripts/release_appimage.sh'), /check_bundle_licences\.js" --count-owed "\$owed"/,
    'the release script counts the owed list some way the gate does not');
});

// A GStreamer stanza reads as build-only when its plugin is not bundled
// (mpegpsmux's GPL-2+ header among them); bundling the plugin makes the row
// false, and only this gate would notice.
test('PLATFORM-013 no plugin a licence row reads as left out is bundled', () => {
  const bundled = new Set(read('linux/appimage/build_appdir.sh')
    .match(/^gst_plugins=\(([^)]*)\)/m)[1].split(/\s+/).filter(Boolean));
  assert.ok(bundled.has('playback'), 'the plugin list was not read');
  const named = L.rows(read('openspec/specs/legal/debian_licences.tsv'))
    .flatMap(([, , , , why = '']) => [...why.matchAll(/plugin (\w+)[^;]*?, not in the AppImage/g)].map((m) => m[1]));
  assert.ok(named.length > 0, 'no row names a plugin left out');
  assert.deepEqual([...new Set(named)].filter((p) => bundled.has(p)), [],
    'bundled now: read those stanzas again before the rows call them build-only');
});

// PLATFORM-015: the page's process runs confined in every Linux package. The
// AppImage tries bubblewrap from its own tree and else names webspace-confine
// to the patch; the snap, where WebKit never starts bubblewrap, names it
// always; and both name the variable the patch reads, at the path the build
// installs the helper to.
test('PLATFORM-015 every package confines the web process by the variable the patch reads', () => {
  const patch = read('linux/wpe_root.patch');
  assert.match(patch, /^\+ {4}const char\* confine = g_getenv\("WEBSPACE_WEB_PROCESS_CONFINE"\);$/m);
  assert.match(patch, /^\+ {8}UTF8CString::unsafeFromUTF8\(sandboxHelperPath\(BWRAP_EXECUTABLE\)\),$/m,
    'bubblewrap is not looked for under the moved root');
  assert.match(read('linux/CMakeLists.txt'), /OUTPUT_NAME "webspace-confine"\)\ninstall\(TARGETS webspace_confine RUNTIME DESTINATION "\$\{INSTALL_BUNDLE_LIB_DIR\}"/);
  const appRun = read('linux/appimage/AppRun');
  assert.match(appRun, /^confine="\$here\/opt\/webspace\/lib\/webspace-confine"$/m);
  assert.match(appRun, /^ {2}export WEBSPACE_WEB_PROCESS_CONFINE="\$confine"$/m);
  assert.match(appRun, /"\$here\/usr\/bin\/bwrap" /, 'AppRun tries a bwrap other than the bundle\'s');
  const snap = read('snap/snapcraft.yaml');
  assert.match(snap, /^ {6}WEBSPACE_WEB_PROCESS_CONFINE: \$SNAP\/opt\/webspace\/lib\/webspace-confine$/m);
  assert.match(snap, /^ {8}-DENABLE_BUBBLEWRAP_SANDBOX=ON \\$/m);
  assert.match(snap, /^ {8}-DBWRAP_EXECUTABLE=\/usr\/bin\/bwrap \\$/m);
  assert.match(snap, /^ {8}-DDBUS_PROXY_EXECUTABLE=\/usr\/bin\/xdg-dbus-proxy \\$/m);
  assert.match(read('linux/appimage/build_appdir.sh'), /^sandbox_programs=\(\/usr\/bin\/bwrap \/usr\/bin\/xdg-dbus-proxy\)$/m,
    'the AppDir carries bwrap or xdg-dbus-proxy at a path the build did not configure');
});

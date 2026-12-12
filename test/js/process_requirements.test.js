// What a check can hold of requirements whose SHALL is a person's act (a store
// answer, a release step, a test-writing convention): each rule here holds the
// part a source text shows, and names in its message what stays a person's.
// Rung 5: these facts live in specs, workflow YAML, pubspec and test sources,
// which no Dart type spans. Each rule is a function over text, so the planted
// mistakes below run the very function the real sources do.
const test = require('node:test');
const assert = require('node:assert/strict');
const { read, files } = require('./helpers/source');
const { debt } = require('./helpers/spec_map');

/** The rows of A11Y-001's declaration table: label, the two answers, the ids it waits on. */
function declaration(spec) {
  const start = spec.indexOf('| Label | iPhone, iPad | Mac | Holds when |');
  assert.ok(start >= 0, 'A11Y-001 keeps its declaration table');
  const rows = [];
  for (const line of spec.slice(start).split('\n').slice(2)) {
    if (!line.startsWith('|')) break;
    const [label, phone, mac, holds] = line.split('|').slice(1, 5).map((c) => c.trim());
    rows.push({ label, phone, mac, holds: holds.match(/[A-Z0-9]+-\d{3}/g) ?? [] });
  }
  return rows;
}

/** A label answered Yes whose requirements still owe a check (A11Y-001). */
function claimedEarly(rows, owed) {
  return rows
    .filter((r) => r.phone === 'Yes' || r.mac === 'Yes')
    .flatMap((r) => r.holds.filter((id) => owed.has(id)).map((id) => `${r.label} waits on ${id}`));
}

/** Captions and Audio Descriptions answered anything but No (A11Y-002). */
function declaredMedia(rows) {
  return rows
    .filter((r) => /^(Captions|Audio Descriptions)$/.test(r.label) && (r.phone !== 'No' || r.mac !== 'No'))
    .map((r) => r.label);
}

/** A page script that reaches the engine's caption tracks (A11Y-002). */
const touchesTracks = (src) => /\bTextTrack\b|\btextTracks\b|\baddTextTrack\b|['"`]track['"`]|<track\b/.test(src);

/** A test that taps a backup row without the platform-interface picker installed (INTEG-003). */
function pickerUnmocked(src) {
  const taps = /tap\(find\.text\('(Export|Import) Settings'\)\)/.test(src);
  const installed = /extends FilePickerPlatform\s+with MockPlatformInterfaceMixin/.test(src)
    && /FilePickerPlatform\.instance\s*=/.test(src);
  return taps && !installed;
}

/** A test that mocks file_picker's channel, which its Linux side never uses (INTEG-003). */
const pickerChannelMocked = (src) => /setMockMethodCallHandler[\s\S]{0,200}filepicker/i.test(src);

/** An Import tap that follows an Export tap without reopening App Settings (INTEG-005). */
function tapsWithoutReopening(src) {
  const exp = src.indexOf("tap(find.text('Export Settings'))");
  if (exp < 0) return false;
  const imp = src.indexOf("tap(find.text('Import Settings'))", exp);
  if (imp < 0) return false;
  return !/openSettings\w*\(|byTooltip\('App Settings'\)/.test(src.slice(exp, imp));
}

/** Each git package of a lock file: its url, ref and resolved commit (EXPORT-003). */
function gitPackages(lock) {
  const out = [];
  for (const m of lock.matchAll(/\n {2}(\w+):\n((?: {4}.*\n)+)/g)) {
    if (!/source: git/.test(m[2])) continue;
    const field = (k) => (m[2].match(new RegExp(`${k}: "?([^"\\n]+)"?`)) ?? [])[1];
    out.push({ name: m[1], url: field('url'), ref: field('ref'), resolved: field('resolved-ref') });
  }
  return out;
}

/** A git package a published tag cannot rebuild (EXPORT-003). */
function unpinned(pkgs) {
  return pkgs
    .filter((p) => !/^https:\/\/github\.com\//.test(p.url ?? '')
      || !/^[0-9a-f]{40}$/.test(p.resolved ?? '')
      || !/^(v?\d[\w.+-]*|[0-9a-f]{40})$/.test(p.ref ?? ''))
    .map((p) => `${p.name} (${p.url} @ ${p.ref})`);
}

/** The primary platforms a workflow builds no release of (PLATFORM-001). */
function unbuilt(workflow) {
  const build = { iOS: /flutter build ipa\b/, Android: /flutter build apk\b/, macOS: /flutter build macos\b[^\n]*--release/ };
  return Object.entries(build).filter(([, re]) => !re.test(workflow)).map(([p]) => p);
}

/** A webview package outside flutter_inappwebview's family, or the family from elsewhere (PLATFORM-004). */
function strayWebviews(pubspec, pkgs) {
  const names = [...pubspec.matchAll(/^ {2}([a-z_0-9]+):/gm)].map((m) => m[1]);
  const stray = names.filter((n) => /webview/.test(n) && !n.startsWith('flutter_inappwebview'));
  const elsewhere = pkgs
    .filter((p) => p.name.startsWith('flutter_inappwebview') && p.url !== 'https://github.com/theoden8/flutter_inappwebview')
    .map((p) => p.name);
  return [...stray, ...elsewhere];
}

/** The release steps the checklist's "Before merging" section leaves out (A11Y-013, A11Y-016). */
function releaseStepsMissing(releasing, steps) {
  const at = releasing.indexOf('## Before merging');
  const end = releasing.indexOf('\n## ', at + 1);
  const section = at < 0 ? '' : releasing.slice(at, end < 0 ? undefined : end);
  return steps.filter((s) => !s.says.test(section)).map((s) => s.id);
}

const RELEASE_STEPS = [
  { id: 'A11Y-013', says: /A11Y-013 checks for\s+each accessibility label answered Yes/ },
  { id: 'A11Y-016', says: /pre-launch report[\s\S]*A11Y-016/ },
];

/** A reissue of every main-frame navigation with no spec saying what the destination sees (NESTED-012). */
function provenanceUnstated(webview, specs) {
  if (!/useShouldOverrideUrlLoading\s*=\s*true/.test(webview)) return false;
  return !specs.some((s) => /Sec-Fetch-Site: none/.test(s) && /no `Referer`/.test(s));
}

const a11y = read('openspec/specs/accessibility/spec.md');
const lock = read('pubspec.lock');
const workflow = read('.github/workflows/build-and-test.yml');
const scripts = files('lib/js', /\.js$/).map((f) => ({ f, src: read(f) }));
const tests = [...files('integration_test', /\.dart$/), ...files('test', /\.dart$/)].map((f) => ({ f, src: read(f) }));
const integration = tests.filter((t) => t.f.startsWith('integration_test/'));

test('A11Y-001: no label is answered Yes while a requirement it holds on owes a check', () => {
  assert.deepEqual(claimedEarly(declaration(a11y), debt()), [],
    'the device check behind a Yes is a person\'s, a release step; this holds only that its requirements are checked');
});

test('A11Y-002: Captions and Audio Descriptions are answered No, and no page script touches a caption track', () => {
  assert.deepEqual(declaredMedia(declaration(a11y)), []);
  assert.deepEqual(scripts.filter((s) => touchesTracks(s.src)).map((s) => s.f), [],
    'captions in web media are the engine\'s; a shim over TextTrack or <track> would come between them and the OS settings');
});

test('INTEG-003: a test that taps a backup row installs a platform-interface picker, and none mocks its channel', () => {
  assert.deepEqual(integration.filter((t) => pickerUnmocked(t.src)).map((t) => t.f), [],
    'swap FilePickerPlatform.instance for a stub with MockPlatformInterfaceMixin in setUpAll');
  assert.deepEqual(tests.filter((t) => pickerChannelMocked(t.src)).map((t) => t.f), [],
    'file_picker on Linux talks to the portal over D-Bus, so a channel mock never answers');
});

test('INTEG-005: a test reopens App Settings between tapping Export and Import Settings', () => {
  assert.deepEqual(integration.filter((t) => tapsWithoutReopening(t.src)).map((t) => t.f), [],
    'Export pops the route before its callback runs, so Import is no longer on screen');
});

test('EXPORT-003: every git dependency is a public repository pinned to a tag or commit', () => {
  const pkgs = gitPackages(lock);
  assert.ok(pkgs.length > 0, 'the lock file names the fork');
  assert.deepEqual(unpinned(pkgs), [],
    'a branch moves after the tag; building a tag from its source is a release step (docs/releasing.md)');
});

test('PLATFORM-001: CI builds a release of every primary platform', () => {
  assert.deepEqual(unbuilt(workflow), []);
});

test('PLATFORM-004: the only webview packages are flutter_inappwebview\'s, from its fork', () => {
  assert.deepEqual(strayWebviews(read('pubspec.yaml'), gitPackages(lock)), [],
    'whether a package is maintained is a reviewer\'s call; this holds which webview the app runs');
});

test('A11Y-013, A11Y-016: the release checklist carries the accessibility checks and the pre-launch report', () => {
  assert.deepEqual(releaseStepsMissing(read('docs/releasing.md'), RELEASE_STEPS), [],
    'a person runs them; this holds that every release is told to');
});

test('NESTED-012: while main-frame navigations are reissued, a spec says what the destination sees', () => {
  const specs = files('openspec', /^spec\.md$/).filter((f) => f.includes('nested-url-blocking')).map(read);
  assert.equal(provenanceUnstated(read('lib/services/webview.dart'), specs), false,
    'a reissued navigation arrives with Sec-Fetch-Site: none and no Referer; say so where nested-url-blocking is read');
});

test('each rule catches the mistake it is for', () => {
  const rows = declaration(a11y);
  const yes = rows.map((r) => (r.label === 'VoiceOver' ? { ...r, phone: 'Yes' } : r));
  const [first] = yes.find((r) => r.label === 'VoiceOver').holds;
  assert.deepEqual(claimedEarly(yes, new Map([[first, 'device check']])), [`VoiceOver waits on ${first}`]);
  assert.deepEqual(declaredMedia(rows.map((r) => (r.label === 'Captions' ? { ...r, mac: 'Yes' } : r))), ['Captions']);
  assert.ok(touchesTracks('for (const t of video.textTracks) t.mode = "hidden";'));
  assert.ok(touchesTracks("document.createElement('track')"));
  assert.ok(!touchesTracks('const trackers = [];'));

  const tapExport = "await tester.tap(find.text('Export Settings'));";
  const tapImport = "await tester.tap(find.text('Import Settings'));";
  assert.ok(pickerUnmocked(tapExport));
  assert.ok(!pickerUnmocked(`class S extends FilePickerPlatform with MockPlatformInterfaceMixin {}
FilePickerPlatform.instance = S();
${tapExport}`));
  assert.ok(pickerChannelMocked(
    "messenger.setMockMethodCallHandler(const MethodChannel('miguelruivo.flutter.plugins.filepicker'), (c) async => null);"));
  assert.ok(tapsWithoutReopening(`${tapExport}\n${tapImport}`));
  assert.ok(!tapsWithoutReopening(`${tapExport}\nawait openSettingsAndScrollTo(x);\n${tapImport}`));

  const pkg = (over) => ({ name: 'flutter_inappwebview', url: 'https://github.com/theoden8/flutter_inappwebview',
    ref: 'v6.2.0', resolved: 'a'.repeat(40), ...over });
  assert.deepEqual(unpinned([pkg({})]), []);
  assert.equal(unpinned([pkg({ ref: 'main' })]).length, 1, 'a branch');
  assert.equal(unpinned([pkg({ url: 'git@example.com:x/y.git' })]).length, 1, 'not a public https repository');
  assert.equal(unpinned([pkg({ resolved: undefined })]).length, 1, 'no commit resolved');

  assert.deepEqual(unbuilt(workflow.replace(/flutter build ipa\b/g, 'flutter build ios-framework')), ['iOS']);
  assert.deepEqual(strayWebviews('dependencies:\n  webview_flutter: ^4.0.0\n', []), ['webview_flutter']);
  assert.deepEqual(strayWebviews('', [pkg({ url: 'https://github.com/someone/flutter_inappwebview' })]), ['flutter_inappwebview']);

  const releasing = read('docs/releasing.md');
  const dropped = releasing.replace(/- A Play release:[\s\S]*?stands in\.\n/, '');
  assert.deepEqual(releaseStepsMissing(dropped, RELEASE_STEPS), ['A11Y-016']);
  const moved = releasing.replace('## Before merging', '## Before merging\n\n## Elsewhere');
  assert.equal(releaseStepsMissing(moved, RELEASE_STEPS).length, 2, 'a step outside the section');

  const reissues = '..useShouldOverrideUrlLoading = true';
  assert.ok(provenanceUnstated(reissues, ['no `Referer`, no `window.opener`']));
  assert.ok(!provenanceUnstated(reissues, ['with no `Referer` and `Sec-Fetch-Site: none`']));
  assert.ok(!provenanceUnstated('..useShouldOverrideUrlLoading = false', []));
});

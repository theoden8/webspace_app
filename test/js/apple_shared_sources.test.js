// One copy of each Apple plugin both Runners need, and one App Group id.
//
// The macOS Runner kept its own copy of the shortcuts plugin and the App
// Intents, differing from iOS's in the App Group id and an availability
// attribute; the id itself was written into eight files across both Runners
// and both share extensions, each with an "update both" comment. These files
// now live once under ios/Runner and the macOS project compiles them from
// there, as it already did TorControllerPlugin.swift (whose own gate is in
// tor_bootstrap_observability.test.js). This keeps it that way.

const test = require('node:test');
const assert = require('node:assert/strict');
const { read, exists, files, code } = require('./helpers/source');

const SHARED = ['AppGroup', 'ContentRuleListPlugin', 'ShareHandoff', 'ShareIntentPlugin', 'ShortcutsPlugin', 'TorControlParsing', 'WebSpaceAppIntents'];
// What the share extensions compile of the Runner's sources: Foundation only.
const EXTENSION = ['AppGroup', 'ShareHandoff'];
const PROJECTS = {
  ios: { pbx: 'ios/Runner.xcodeproj/project.pbxproj', path: (n) => `path = ${n}.swift; sourceTree = "<group>"` },
  macos: { pbx: 'macos/Runner.xcodeproj/project.pbxproj', path: (n) => `path = ../ios/Runner/${n}.swift; sourceTree = SOURCE_ROOT` },
};

/** File names a native target's Sources phase compiles. */
function compiledBy(pbx, target) {
  const block = pbx.match(new RegExp(
    `/\\* ${target} \\*/ = \\{\\s*isa = PBXNativeTarget;[\\s\\S]*?buildPhases = \\(([\\s\\S]*?)\\);`));
  assert.ok(block, `no native target ${target}`);
  const phase = block[1].match(/(\w{24}) \/\* Sources \*\//);
  assert.ok(phase, `${target} has no Sources phase`);
  const files = pbx.match(new RegExp(`${phase[1]} /\\* Sources \\*/ = \\{[\\s\\S]*?files = \\(([\\s\\S]*?)\\);`));
  return [...files[1].matchAll(/\/\* (\S+) in Sources \*\//g)].map((m) => m[1]);
}

test('each shared source exists once, under ios/Runner', () => {
  for (const name of SHARED) {
    assert.ok(exists(`ios/Runner/${name}.swift`), `ios/Runner/${name}.swift is missing`);
    assert.ok(!exists(`macos/Runner/${name}.swift`),
      `macos/Runner/${name}.swift is a second copy, which will drift`);
  }
});

test('both Runners compile every shared source', () => {
  for (const [platform, { pbx: rel, path }] of Object.entries(PROJECTS)) {
    const pbx = read(rel);
    const compiled = compiledBy(pbx, 'Runner');
    for (const name of SHARED) {
      assert.ok(pbx.includes(path(name)), `${rel} must reference the ${platform} path of ${name}.swift`);
      assert.ok(compiled.includes(`${name}.swift`), `${rel}: the Runner target does not compile ${name}.swift`);
    }
  }
});

// Xcode resolves a duplicated object id to either definition, so a project
// that names a file twice can build from the wrong path on one machine and
// not another. A merge of two Xcode saves is how this happens.
test('no project defines an object id twice', () => {
  for (const { pbx: rel } of Object.values(PROJECTS)) {
    const ids = [...read(rel).matchAll(/^\t\t(\w{24}) \/\*[^*]*\*\/ = \{/gm)].map((m) => m[1]);
    const twice = ids.filter((id, i) => ids.indexOf(id) !== i);
    assert.deepEqual(twice, [], `${rel} defines these ids twice`);
  }
});

// The team comes from Configs/Signing.xcconfig, so CI and contributors build
// without one and a release machine sets it in Signing.local.xcconfig
// (docs/releasing-macos.md). Xcode's Signing & Capabilities editor writes the
// literal id instead.
test('the macOS project takes its team from the signing config', () => {
  const teams = [...read(PROJECTS.macos.pbx).matchAll(/DEVELOPMENT_TEAM = ([^;]*);/g)].map((m) => m[1]);
  assert.ok(teams.length > 0, 'no DEVELOPMENT_TEAM in the macOS project');
  for (const team of teams) {
    assert.equal(team, '"$(WEBSPACE_TEAM_ID)"', 'set the team in Signing.local.xcconfig, not the project');
  }
});

test('both share extensions compile the App Group and the hand-off, and nothing Flutter', () => {
  for (const { pbx: rel } of Object.values(PROJECTS)) {
    const compiled = compiledBy(read(rel), 'ShareExtension');
    for (const name of EXTENSION) {
      assert.ok(compiled.includes(`${name}.swift`), `${rel}: the ShareExtension does not compile ${name}.swift`);
    }
    for (const name of SHARED.filter((n) => !EXTENSION.includes(n))) {
      assert.ok(!compiled.includes(`${name}.swift`), `${rel}: the ShareExtension compiles ${name}.swift`);
    }
  }
  for (const name of EXTENSION) {
    assert.doesNotMatch(read(`ios/Runner/${name}.swift`), /^\s*import\s+(?!Foundation\b)/m,
      `${name}.swift is compiled into the extensions, so it imports Foundation only`);
  }
});

// What the share sheet offers WebSpace for is the extension's activation
// rule, which no test can drive: one web link or shared text on both, and on
// iOS one file, an HTML page shared as a file (LIR-006, LIR-007). Each
// extension hands off through ShareHandoff, whose round trip with the app's
// ShareIntentPlugin is ios/RunnerTests/ShareHandoffTests.swift.
test('LIR-006, LIR-007: each share extension is offered for one link or text, and hands off through ShareHandoff', () => {
  const rules = {
    ios: { NSExtensionActivationSupportsWebURLWithMaxCount: '<integer>1</integer>',
      NSExtensionActivationSupportsText: '<true/>',
      NSExtensionActivationSupportsFileWithMaxCount: '<integer>1</integer>' },
    macos: { NSExtensionActivationSupportsWebURLWithMaxCount: '<integer>1</integer>',
      NSExtensionActivationSupportsText: '<true/>' },
  };
  for (const [platform, want] of Object.entries(rules)) {
    const plist = read(`${platform}/ShareExtension/Info.plist`);
    const rule = plist.match(/<key>NSExtensionActivationRule<\/key>\s*<dict>([\s\S]*?)<\/dict>/);
    assert.ok(rule, `${platform}: the share extension has no activation rule`);
    const got = Object.fromEntries([...rule[1].matchAll(/<key>(\w+)<\/key>\s*(<[^>]+>(?:[^<]*<\/\w+>)?)/g)]
      .map((m) => [m[1], m[2]]));
    assert.deepEqual(got, want, `${platform}: the share extension's activation rule`);
    const controller = code(read(`${platform}/ShareExtension/ShareViewController.swift`));
    assert.match(controller, /ShareHandoff\.shareUrl\(for:/, `${platform}: the extension builds its own share URL`);
    assert.doesNotMatch(controller, /URLComponents\(\)/, `${platform}: the extension builds its own share URL`);
    assert.match(controller, /completeRequest\(returningItems: nil/, `${platform}: the extension never completes its request`);
  }
  assert.match(code(read('ios/Runner/ShareIntentPlugin.swift')), /ShareHandoff\.target\(ofShare:/,
    'the app reads a share URL other than as the extensions write it');
});

test('the shared plugins pick their Flutter module per platform', () => {
  for (const name of SHARED) {
    const src = code(read(`ios/Runner/${name}.swift`));
    if (!/import Flutter/.test(src)) continue;
    assert.match(src, /#if canImport\(FlutterMacOS\)\s*\n\s*(?:import Cocoa\s*\n\s*)?import FlutterMacOS/,
      `ios/Runner/${name}.swift must import FlutterMacOS when it is there and Flutter otherwise`);
  }
});

test('the App Group id is written in AppGroup.swift alone', () => {
  const swift = [...files('ios', /\.swift$/), ...files('macos', /\.swift$/)]
    .filter((f) => f !== 'ios/Runner/AppGroup.swift' && !f.includes('/Pods/'));
  const hits = swift.filter((f) => read(f).includes('group.org.codeberg.theoden8.webspace'));
  assert.deepEqual(hits, [], 'read AppGroup.id instead');
});

test('the type-check covers every shared source', () => {
  const check = read('tool/swift_typecheck/check.sh');
  for (const name of SHARED) {
    assert.match(check, new RegExp(`\\b${name}\\b`), `tool/swift_typecheck/check.sh must type-check ${name}.swift`);
  }
});

// The App Group write and its reader are SiteEntityResolution's, round-tripped
// by ios/RunnerTests/SiteEntityResolutionTests.swift; what no test can run is
// the picker's refresh, so the order is held here: both lists written, then
// the App Shortcuts parameters invalidated (HS-009).
test('HS-009: syncSites writes both lists through SiteEntityResolution, then refreshes the picker', () => {
  const plugin = code(read('ios/Runner/ShortcutsPlugin.swift'));
  const body = plugin.match(/func syncSites\([\s\S]*?\n {2}\}\n/);
  assert.ok(body, 'ShortcutsPlugin has no syncSites');
  const at = (pattern) => {
    const i = body[0].search(pattern);
    assert.ok(i >= 0, `syncSites lacks ${pattern}`);
    return i;
  };
  const sites = at(/SiteEntityResolution\.save\(sites, key: AppGroup\.shortcutSitesKey/);
  const tombs = at(/SiteEntityResolution\.save\(tombs, key: AppGroup\.shortcutTombstonesKey/);
  const refresh = at(/WebSpaceShortcuts\.updateAppShortcutParameters\(\)/);
  assert.ok(sites < refresh && tombs < refresh, 'the picker refreshes before the lists are written');
  assert.doesNotMatch(plugin, /JSONSerialization/, 'ShortcutsPlugin writes a list SiteEntityResolution does not read');
  assert.doesNotMatch(code(read('ios/Runner/WebSpaceAppIntents.swift')), /JSONSerialization/,
    'the intents read a list other than as SiteEntityResolution writes it');
});

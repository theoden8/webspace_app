// HSW-002: Android offers one home screen widget, WebspaceWidget, a receiver
// in the manifest with its own appwidget-provider descriptor that asks its
// configure screen of WidgetConfigureActivity.
// Rung 5: a provider missing from the manifest compiles, and the launcher
// simply never offers it.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { read, exists, REPO: ROOT } = require('./helpers/source');

const MANIFEST = 'android/app/src/main/AndroidManifest.xml';
const WIDGET = 'android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget/WebspaceWidget.kt';

function providers() {
  const manifest = read(MANIFEST);
  return [...manifest.matchAll(/<receiver[^>]*android:name="\.homewidget\.(\w+)"[\s\S]*?<\/receiver>/g)]
    .filter((m) => /android\.appwidget\.provider/.test(m[0]))
    .map((m) => ({ cls: m[1] }));
}

test('HSW-002: Android offers one widget', () => {
  assert.deepEqual(providers().map((p) => p.cls), ['WebspaceWidget']);
});

test('HSW-002: each provider is a receiver with its descriptor', () => {
  const manifest = read(MANIFEST);
  for (const { cls } of providers()) {
    const m = manifest.match(new RegExp(
      `<receiver[^>]*android:name="\\.homewidget\\.${cls}"[\\s\\S]*?</receiver>`));
    assert.ok(m, `${cls} is declared in the manifest`);
    assert.match(m[0], /android\.appwidget\.action\.APPWIDGET_UPDATE/, `${cls} takes updates`);
    const xml = m[0].match(/android:resource="@xml\/(\w+)"/);
    assert.ok(xml, `${cls} names its appwidget-provider descriptor`);
    const file = `android/app/src/main/res/xml/${xml[1]}.xml`;
    assert.ok(exists(file), `${file} exists`);
    assert.match(read(file), /android:configure="org\.codeberg\.theoden8\.webspace\.homewidget\.WidgetConfigureActivity"/,
      `${file} configures through WidgetConfigureActivity`);
  }
});

// HSW-009: every widget and control the iOS extension declares is in its
// bundle, and the extension is a target the app embeds, sharing the app's
// App Group, so the files the app writes are the files it reads. Rung 5: a
// widget left out of the bundle compiles, and the gallery never offers it.
const IOS_WIDGETS = 'ios/HomeWidgets/HomeWidgets.swift';
const PBX = 'ios/Runner.xcodeproj/project.pbxproj';

test('HSW-009: the iOS bundle offers every widget and control it declares', () => {
  const src = read(IOS_WIDGETS);
  const declared = [...src.matchAll(/^struct (\w+): (?:Widget|ControlWidget) \{/gm)].map((m) => m[1]);
  assert.deepEqual(declared, ['WebspaceWidget', 'SearchControl', 'SiteControl'], 'one widget and two controls');
  const body = read('ios/HomeWidgets/HomeWidgetsBundle.swift');
  for (const name of declared) {
    assert.match(body, new RegExp(`\\b${name}\\(\\)`), `${name} is in the bundle`);
  }
});

test('HSW-009: the extension is embedded and shares the App Group', () => {
  const pbx = read(PBX);
  assert.match(pbx, /\/\* HomeWidgets\.appex in Embed App Extensions \*\/,/, 'the app embeds it');
  assert.match(pbx, /PRODUCT_BUNDLE_IDENTIFIER = org\.codeberg\.theoden8\.webspace\.HomeWidgets;/);
  const group = (file) => [...read(file).matchAll(/<string>(group\.[^<]+)<\/string>/g)].map((m) => m[1]);
  assert.deepEqual(group('ios/HomeWidgets/HomeWidgets.entitlements'), group('ios/Runner/Runner.entitlements'));
  assert.ok(group('ios/Runner/Runner.entitlements').length > 0, 'the app has a group');
});

// The extension's Info.plist reads the app's version from FLUTTER_BUILD_NAME
// and FLUTTER_BUILD_NUMBER, which only Generated.xcconfig defines: a
// configuration without it builds an extension with no CFBundleVersion, which
// a device refuses to install ("Invalid placeholder attributes"). Rung 5: the
// build succeeds and nothing before an install says so.
test('HSW-009: every configuration of the extension takes the app\'s version', () => {
  const pbx = read(PBX);
  const list = pbx.match(/Build configuration list for PBXNativeTarget "HomeWidgets" \*\/ = \{[^}]*?buildConfigurations = \(([^)]*)\)/);
  assert.ok(list, 'the extension has a configuration list');
  const ids = [...list[1].matchAll(/(\w{24}) \/\*/g)].map((m) => m[1]);
  assert.equal(ids.length, 6, 'Debug, Release, Profile and their -direct twins');
  for (const id of ids) {
    const config = pbx.match(new RegExp(`\\t${id} /\\* ([\\w-]+) \\*/ = \\{\\n\\t+isa = XCBuildConfiguration;\\n\\t+baseConfigurationReference = (\\w{24})`));
    assert.ok(config, `${id} has a base configuration`);
    assert.match(pbx, new RegExp(`${config[2]} /\\* Generated\\.xcconfig \\*/ = \\{isa = PBXFileReference`),
      `${config[1]} is based on Generated.xcconfig`);
  }
  const plist = read('ios/HomeWidgets/Info.plist');
  assert.match(plist, /<key>CFBundleVersion<\/key>\s*<string>\$\(FLUTTER_BUILD_NUMBER\)<\/string>/);
});

// HSW-008: the Kotlin reader's test runs in CI, beside the Dart and Swift
// readers', or the shared fixture holds only two of the three.
test('HSW-008: CI runs the Android JVM tests that read the shared fixture', () => {
  assert.ok(exists('android/app/src/test/kotlin/org/codeberg/theoden8/webspace/homewidget/HomeWidgetSnapshotTest.kt'));
  assert.match(read('.github/workflows/build-and-test.yml'), /\.\/gradlew :app:test\w*UnitTest/,
    'the Android job runs the app\'s JVM tests');
});

// A window has no decor view, so PhoneWindow.getInsetsController throws a
// NullPointerException, until setContentView (or decorView) installs one.
// Rung 5: it compiles, and only a launch on a device finds it.
test('every activity asks for its insets controller once its window has content', () => {
  const { readdirSync, statSync } = require('node:fs');
  const path = require('node:path');
  const root = path.join(__dirname, '..', '..');
  const walk = (dir) => readdirSync(dir).flatMap((f) => {
    const p = path.join(dir, f);
    return statSync(p).isDirectory() ? walk(p) : p.endsWith('.kt') ? [p] : [];
  });
  const late = [];
  for (const file of walk(path.join(root, 'android/app/src/main/kotlin'))) {
    const src = read(path.relative(root, file));
    const create = src.indexOf('override fun onCreate(');
    if (create === -1) continue;
    const end = src.indexOf('\n    }\n', create);
    const body = src.slice(create, end);
    const ask = body.indexOf('getInsetsController(');
    if (ask === -1) continue;
    const content = body.indexOf('setContentView(');
    if (content === -1 || ask < content) late.push(path.relative(root, file));
  }
  assert.deepEqual(late, [], 'getInsetsController before setContentView');
});

// What a widget shows in one cell sits among app icons: an icon-sized plate
// with a label under it, not a background stretched over the cell: the
// widget's folder face (WebspaceFace.folder).
// Rung 5: RemoteViews has no aspect ratio a layout could hold.
test('a one-cell face is an icon-sized plate with a label, as the icons beside it', () => {
  const { readdirSync } = require('node:fs');
  const path = require('node:path');
  const res = 'android/app/src/main/res';
  const dir = path.join(__dirname, '..', '..', res, 'xml');
  const ones = readdirSync(dir).filter((f) => f.startsWith('home_widget_')).map((f) => read(`${res}/xml/${f}`))
    .filter((d) => /targetCellWidth="1"/.test(d) && /targetCellHeight="1"/.test(d))
    .map((d) => d.match(/initialLayout="@layout\/(\w+)"/)[1]);
  const widget = read(WIDGET);
  const fn = widget.match(/WebspaceFace\.folder -> (\w+)\(/)[1];
  const folder = widget.match(new RegExp(`private fun ${fn}\\([^)]*\\) =\\s+RemoteViews\\(context\\.packageName, R\\.layout\\.(\\w+)\\)`))[1];
  assert.deepEqual(ones, [], 'no descriptor places a one-cell widget of its own');
  const names = [folder];
  assert.deepEqual(names, ['widget_folder_tile']);
  for (const name of names) {
    const layout = read(`${res}/layout/${name}.xml`);
    assert.match(layout, /android:layout_width="58dp"\s+android:layout_height="58dp"/, `${name}: an icon-sized plate`);
    assert.match(layout, /<TextView/, `${name}: a label under it`);
  }
});

// The configure screen's Done button redrew the widget with `refresh(..., id)`
// inside `TextView(this).apply { }`, where `id` is the button's own view id:
// the widget was never redrawn and kept the webspace it was placed with.
// Rung 5: both readings compile. WidgetScreensTest catches it as it runs.
test('a configure choice is saved by the button it was made for', () => {
  const src = read('android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget/WidgetConfigureActivity.kt');
  assert.doesNotMatch(src, /setOnCheckedChangeListener/, 'no pick read back from a view id');
  assert.doesNotMatch(src, /\bva[lr] id\b/, 'no field named id for an apply block to shadow');
  assert.match(src, /setOnClickListener \{ save\(option\.first\) \}/);
});

// Robolectric runs each widget screen in Android's own framework code: a
// screen no test opens is one only a phone finds broken. Rung 5: nothing
// ties an Activity to a test that launches it.
test('every widget screen is opened by a Robolectric test', () => {
  const { readdirSync } = require('node:fs');
  const path = require('node:path');
  const dir = 'android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget';
  const screens = readdirSync(path.join(__dirname, '..', '..', dir))
    .flatMap((f) => [...read(`${dir}/${f}`).matchAll(/^class (\w+) : Activity\(\)/gm)].map((m) => m[1]));
  assert.ok(screens.length >= 3, 'search, configure, folder');
  const tests = read('android/app/src/test/kotlin/org/codeberg/theoden8/webspace/homewidget/WidgetScreensTest.kt');
  assert.match(tests, /@RunWith\(RobolectricTestRunner::class\)/);
  for (const s of screens) assert.match(tests, new RegExp(`buildActivity\\(${s}::class\\.java`), `${s} is opened`);
});

// Launcher3 honours targetCellWidth/Height only when the minimum size fits
// that many cells in every profile it supports, landscape included, and takes
// the largest span any profile needs otherwise: a 1x1 whose minHeight
// overflows a landscape row was placed two rows tall in portrait. A landscape
// row is 66m - 15 dp (Android's widget sizing table), less the launcher's
// padding and spacing, for which 30dp is left. Rung 5: aapt takes any size.
test('every widget fits its target rows in a landscape grid', () => {
  const { readdirSync } = require('node:fs');
  const path = require('node:path');
  const res = 'android/app/src/main/res/xml';
  for (const f of readdirSync(path.join(__dirname, '..', '..', res)).filter((n) => n.startsWith('home_widget_'))) {
    const d = read(`${res}/${f}`);
    const rows = Number(d.match(/targetCellHeight="(\d+)"/)[1]);
    const room = 66 * rows - 15 - 30;
    for (const key of ['minHeight', 'minResizeHeight']) {
      const m = d.match(new RegExp(`android:${key}="(\\d+)dp"`));
      if (m) assert.ok(Number(m[1]) <= room, `${f}: ${key} ${m[1]}dp overflows ${rows} landscape row(s) (${room}dp)`);
    }
  }
});

// HSW-009: the iOS widgets' tests on a simulator compile every file of the
// extension but its entry point, each a link to the file the Xcode project
// compiles, and CI's Apple job runs them. Rung 5: a file left out of the
// package compiles in the app and is drawn by no test.
test('HSW-009: the iOS widget tests reach every widget file and run in CI', () => {
  const dir = 'tool/ios_widget_tests/Sources/HomeWidgets';
  const linked = fs.readdirSync(path.join(ROOT, dir)).sort();
  const sources = fs.readdirSync(path.join(ROOT, 'ios/HomeWidgets'))
    .filter((f) => f.endsWith('.swift') && f !== 'HomeWidgetsBundle.swift');
  assert.deepEqual(linked, [...sources, 'AppGroup.swift'].sort());
  for (const f of linked) {
    const target = fs.readlinkSync(path.join(ROOT, dir, f));
    const expected = f === 'AppGroup.swift' ? '../../../../ios/Runner/AppGroup.swift' : `../../../../ios/HomeWidgets/${f}`;
    assert.equal(target, expected, `${f} links to the file the app compiles`);
  }
  assert.match(read('.github/workflows/build-and-test.yml'), /tool\/ios_widget_tests\/run\.sh/);
  assert.doesNotMatch(read('ios/HomeWidgets/HomeWidgets.swift'), /@main/, 'the entry point stays in its own file');
});

// A grid item's bitmap is resolved by index against a cache the launcher may
// take from the widget's own views, so it showed the bar's search dot in
// place of a folder; an item's picture goes as an Icon.
test('grid items pass their pictures as icons', () => {
  const src = read('android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget/HomeWidgetListService.kt');
  const outside = src.replace(/private fun picture\([\s\S]*?\n {8}\}\n/, '');
  assert.ok(!/setImageViewBitmap/.test(outside), 'an item sets a bitmap outside picture()');
  assert.ok(/setImageViewIcon\(R\.id\.i_icon, Icon\.createWithBitmap/.test(src));
});

// A ViewAnimator plays its in-animation on every setDisplayedChild, and a
// widget's views are applied again on each draw and each grid fill, so an
// opened folder grew six times over. The open folder is a layout of its own
// whose layoutAnimation runs once, when the launcher inflates it.
test('HSW-002: an opened folder animates once, by its own layout', () => {
  const res = 'android/app/src/main/res/layout';
  for (const f of fs.readdirSync(path.join(ROOT, res)).filter((f) => f.startsWith('widget_'))) {
    assert.doesNotMatch(read(`${res}/${f}`), /<(ViewFlipper|ViewAnimator|AdapterViewFlipper)\b/, `${f} holds a view that replays its animation`);
  }
  const dir = 'android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget';
  for (const f of fs.readdirSync(path.join(ROOT, dir))) {
    assert.doesNotMatch(read(`${dir}/${f}`), /setDisplayedChild|showNext|showPrevious/, `${f} switches a widget's page in place`);
  }
  for (const origin of ['start', 'middle', 'end']) {
    assert.match(read(`${res}/widget_search_open_${origin}.xml`), new RegExp(`android:layoutAnimation="@anim/widget_card_${origin}"`));
    assert.match(read(`${res}/widget_search_close_${origin}.xml`), new RegExp(`android:layoutAnimation="@anim/widget_close_${origin}"`),
      `closing shrinks the card back into the ${origin} column it grew from`);
  }
});

// A widget drawn through a manager got from an activity binds its grids'
// RemoteViewsService to that activity, which the folder panel finishes at once:
// Android logs a leaked ServiceConnection on every folder opened.
// Rung 5: any Context compiles; Robolectric's manager binds no service.
test('the widget manager is got from the application context', () => {
  const dir = 'android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget';
  for (const f of fs.readdirSync(path.join(ROOT, dir))) {
    for (const m of read(`${dir}/${f}`).matchAll(/AppWidgetManager\.getInstance\(([^)]*)\)/g)) {
      assert.match(m[1], /^(app|applicationContext|context\.applicationContext)$/, `${f}: getInstance(${m[1]})`);
    }
  }
});

// A tap on a widget that lands on no button opens the app, so a near miss of
// a page arrow left the home screen. The folders face sits on a button that
// does nothing, and no button of it is disabled, which would pass the tap on
// (rung 5: SwiftUI has no type for "no tap here opens the app").
test('HSW-009 a tap that misses a button on the iOS folders face stays in the widget', () => {
  const src = fs.readFileSync('ios/HomeWidgets/HomeWidgets.swift', 'utf8');
  assert.match(src, /Button\(intent: StayInWidget\(\)\)[\s\S]{0,200}FoldersView\(entry: entry/,
    'the folders face is drawn over a button that keeps a missed tap in the widget');
  assert.match(src, /\.contentMarginsDisabled\(\)/,
    'the margins, where a miss also lands, are the widget\'s own to cover');
  assert.doesNotMatch(src, /\.disabled\(/, 'a disabled button passes its tap through to the app');
});

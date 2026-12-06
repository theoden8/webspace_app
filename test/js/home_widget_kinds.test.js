// HSW-002: every kind of home screen widget the Kotlin `WidgetKind` names is
// a receiver in the manifest with its own appwidget-provider descriptor, and
// every descriptor asks its configure screen of WidgetConfigureActivity.
// Rung 5: a provider missing from the manifest compiles, and the launcher
// simply never offers it.

const test = require('node:test');
const assert = require('node:assert/strict');
const { read, exists } = require('./helpers/source');

const KOTLIN = 'android/app/src/main/kotlin/org/codeberg/theoden8/webspace/homewidget/WidgetConfig.kt';
const MANIFEST = 'android/app/src/main/AndroidManifest.xml';

function providers() {
  const src = read(KOTLIN);
  const body = src.slice(src.indexOf('fun provider()'), src.indexOf('companion object'));
  return [...body.matchAll(/(\w+) -> (\w+)::class\.java/g)].map((m) => ({ kind: m[1], cls: m[2] }));
}

test('HSW-002: WidgetKind names six providers', () => {
  const found = providers();
  assert.equal(found.length, 6, 'one provider per kind');
  assert.equal(new Set(found.map((p) => p.cls)).size, 6, 'each kind its own provider');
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

// The harness conventions every integration test keeps (INTEG-004, INTEG-008).
//
// A test that runs the app reads and writes SharedPreferences through the
// page; without demo mode and an in-memory store it would write a desktop
// runner's real preferences and start from whatever an earlier run left
// there. Which file runs the app is read from its source, as the rung-5 gate
// it is: no type marks a test as one that pumps the page.

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const source = require('./helpers/source');

const files = source.files('integration_test', /_test\.dart$/)
  .filter((f) => path.dirname(f) === 'integration_test')
  .map((f) => ({ name: path.basename(f), text: source.code(source.read(f)) }));

const RUNS_APP = /\b(?:WebSpaceApp|WebSpacePage)\(|\bapp\.main\(|\brunApp\(/;
const runsApp = files.filter((f) => RUNS_APP.test(f.text));

test('INTEG-008: every integration test initialises the integration binding in main', () => {
  assert.ok(files.length > 20, `found only ${files.length} integration tests`);
  for (const { name, text } of files) {
    const main = text.search(/\bvoid main\(\)/);
    assert.ok(main >= 0, `${name} has no main()`);
    const bind = text.indexOf('IntegrationTestWidgetsFlutterBinding.ensureInitialized()', main);
    assert.ok(bind >= 0, `${name}: main() never initialises IntegrationTestWidgetsFlutterBinding`);
  }
});

test('INTEG-004: a test that runs the app sets demo mode and an in-memory store before it does', () => {
  assert.ok(runsApp.length > 10, `found only ${runsApp.length} tests that run the app`);
  for (const { name, text } of runsApp) {
    const run = text.search(RUNS_APP);
    const demo = text.search(/\bisDemoMode = true\b|\bseedDemoData\(/);
    const store = text.search(/SharedPreferences\.setMockInitialValues\(/);
    assert.ok(demo >= 0, `${name} runs the app without isDemoMode = true`);
    assert.ok(store >= 0, `${name} runs the app without SharedPreferences.setMockInitialValues`);
    assert.ok(demo < run && store < run,
      `${name}: demo mode and the in-memory store come after the app is first run`);
  }
});

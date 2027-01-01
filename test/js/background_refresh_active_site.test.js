// Background-refresh active-site gate.
//
// Android's WorkManager tick (NOTIF-005-A) fires whenever the Flutter engine
// is reachable, the foreground included, so an ungated handler reloads the
// page the user is currently reading. The handler was written when only iOS's
// BGAppRefreshTask could reach it, where the app is suspended by definition.
//
// The reload happens inside `_WebSpacePageState`, which no widget test can
// drive without a live engine and a wired platform channel, so this is a
// structural guard in the style of native_bgtask_completion_funnel.

const test = require('node:test');
const assert = require('node:assert/strict');
const { read } = require('./helpers/source');

const rel = 'lib/controllers/background_sites_controller.dart';
const src = read(rel);

const assignment = src.match(
  /BackgroundTaskService\.instance\.onBackgroundRefresh = \(\) async \{([\s\S]*?)\n {4}\};/);
const handler = assignment?.[1] ?? '';

test('the background-refresh handler is wired', () => {
  assert.ok(assignment, `${rel} must assign onBackgroundRefresh`);
});

// NOTIF-006: the pages are running (NOTIF-023), so a reload there only loses
// what the user left in them. Which states count as on screen is
// AppLifecycleEngine.refreshTickOnScreen's, unit-tested in
// test/app_lifecycle_engine_test.dart.
test('a tick with the app on screen returns before the wake', () => {
  const onScreen = /AppLifecycleEngine\.refreshTickOnScreen\(\s*WidgetsBinding\.instance\.lifecycleState\)\) \{([\s\S]*?)\n {6}\}/
    .exec(handler);
  assert.ok(onScreen, `${rel} must ask whether the app is on screen`);
  assert.match(onScreen[1], /return;\s*$/);
  assert.doesNotMatch(onScreen[1], /reload\w*\(|wake\(/,
    'nothing is reloaded while the app is on screen');
});

test('no timer reloads a site while the app is open', () => {
  assert.doesNotMatch(src, /Timer\.periodic/);
  assert.equal(src.match(/reloadAndRepaint\(/g).length, 1,
    'the wake is the one that reloads');
});

// NOTIF-013: the OS task ends when this handler returns. Handing the
// backgrounded branch anything that returns once reloads are merely issued
// (as _refreshNotificationSites does) lets iOS suspend the app before a page
// has loaded, so no page JS ever runs in a wake.
test('the backgrounded branch runs the wake that waits for the pages', () => {
  assert.match(handler, /\n {6}await wake\(\);\s*$/,
    `${rel} must run wake when the app is not resumed`);
  const wake = /Future<void> wake\(\) async \{([\s\S]*?)\n {2}\}/.exec(src);
  assert.ok(wake, `${rel} must define wake`);
  assert.match(wake[1], /await _wakeEngine\.wake\(/,
    'wake must await the engine, or it returns before the pages settle');
  const service = read('lib/services/background_task_service.dart');
  // The task completes once, in the finally of the try that awaits the
  // handler, so it never ends before the handler has returned.
  assert.match(service, /try \{[\s\S]*?await cb\(\);[\s\S]*?\} finally \{[\s\S]*?await bgRefreshDidComplete\(success: success\);/,
    'the OS task must be completed only after the Dart handler has returned');
  assert.equal(service.match(/bgRefreshDidComplete\(success:/g).length, 1,
    'the OS task is completed in one place');
});

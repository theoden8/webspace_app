// Cookie commit funnel gate (PAUSE-023, NOTIF-022, issue #524).
//
// When cookies reach disk has one owner, CookieCommits, and the callers that
// decide the moments: leaving the foreground starts the periodic commit,
// coming back stops it, and a background wake commits before it returns and
// ends the OS task. The owner's timing is test/cookie_commits_test.dart; this
// holds the callers. Rung 5: no type says a method must make a call, and the
// wake's end is a controller method outside the wake's step table (lifting it
// means a step of `BackgroundWakeEngine.table` that commits, printed into the
// model as the wake's last await).

const test = require('node:test');
const assert = require('node:assert/strict');
const { dartFiles, methodBody, read } = require('./helpers/source');

const lifecycle = 'lib/controllers/app_lifecycle_controller.dart';
const background = 'lib/controllers/background_sites_controller.dart';

test('PAUSE-023: leaving commits until the app comes back', () => {
  assert.match(methodBody('_backgrounded', { file: lifecycle }),
    /if \(pausePlan\.flushCookies\) cookies\.leave\(\);/,
    'the pause starts the periodic commit wherever the plan flushes');
  assert.match(methodBody('_foregrounded', { file: lifecycle }),
    /cookies\.back\(\);/, 'the resume stops it');
});

test('NOTIF-022: a wake commits after its pages and before it returns', () => {
  const body = methodBody('wake', { file: background });
  const ran = body.indexOf('await _wakeEngine.wake(');
  const committed = body.indexOf('await _cookies.now();');
  assert.ok(ran >= 0, 'the wake runs its engine');
  assert.ok(committed > ran,
    'the commit is awaited after the engine, so returning ends the OS task '
    + 'only once the pages\' cookies are on disk');
});

test('only CookieCommits commits the cookie jars', () => {
  const callers = [];
  for (const rel of dartFiles()) {
    if (rel === 'lib/services/cookie_manager.dart') continue;
    read(rel).split('\n').forEach((line, i) => {
      if (/_cookieManager\.flush\b|cookies\.flush\(\)|plugin\.flush\(\)/.test(line)
          && !/flush: _cookieManager\.flush/.test(line)) {
        callers.push(`${rel}:${i + 1}`);
      }
    });
  }
  assert.deepEqual(callers, [],
    'a cookie flush goes through CookieCommits, whose callers this gate holds');
});

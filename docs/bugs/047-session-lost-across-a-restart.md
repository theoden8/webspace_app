# BUG-047: A site's session is gone after the app restarts

Status: open

**Spec:** [webview-pause-lifecycle](../../openspec/specs/webview-pause-lifecycle/spec.md) PAUSE-023,
[web-push-notifications](../../openspec/specs/web-push-notifications/spec.md) NOTIF-022
**Issues:** #524, #525
**Related:** [BUG-007](007-native-shared-state-races.md) attempt 4 (the fork's poisoned cookie memo)
**Tests:** [test/cookie_commits_test.dart](../../test/cookie_commits_test.dart),
[test/js/cookie_commits_funnel.test.js](../../test/js/cookie_commits_funnel.test.js),
[test/js/global_cookie_clear_funnel.test.js](../../test/js/global_cookie_clear_funnel.test.js)

## Symptom

A site that is not incognito comes back signed out, or with its cookie
preferences reset, after the app restarts on Android. In August it showed
only on launches from a home screen shortcut. In November it came back
after an app update.

## Root mechanism / invariant

A cookie the page holds is on disk whenever the OS can kill the process.
Two things break it: an op that empties a site's jar (the August cause), and
a write that never reaches disk. Chromium commits cookies about every 30
seconds, and every kill Android makes (an app update, a swipe from recents, a
memory reclaim, the freezer's reclaim of a cached process) lands while the app
is away from the foreground. Pages keep writing there: a response in flight
lands, notification and background-audio sites keep running (NOTIF-011,
BGAUDIO-002), and a wake reloads pages or opens headless checks (NOTIF-016).
A site that rotates its session cookie and loses the new one sends the old
one next time, which the server has already retired.

## Fix attempts

1. **2026-08-13, #526 (`ea963115c`).** The unscoped `deleteAllCookies()`
   became legacy-only, behind a gate, and the fork stopped poisoning its
   static cookie memo (BUG-007 attempt 4). The pause committed the cookie
   jars once, unawaited (PAUSE-023). *Why:* the startup sweep's clear wiped
   a live container once a shortcut launch had read its cookies first.
   *Why partial:* the one commit on leaving covers writes made before the
   app left, not those made while away, and a wake returned without one.
2. **2026-11-30, this change.** `CookieCommits` owns when the jars commit:
   at once on leaving, every 2 seconds until the app comes back, and awaited
   before a wake returns and ends the OS task (NOTIF-022). *Why:* a write made
   while away reaches disk within 2 seconds, and a wake's writes before the
   process can be frozen again. *Why partial:* a kill within 2 seconds of a
   write still loses it.
3. **2026-11-30, this change.** The fork's Android `setCookie` and
   `deleteCookies` wrote to `CookieManager.getInstance()` whatever webview
   they were given, and their Dart side never sent its id, so the cookies an
   import or an archive's open queue (`ContainerCookieQueue.pushInto`) landed
   in the default jar, which a container never reads. Both now resolve the
   webview's profile as `deleteCookie` and `getCookies` did; the app pins the
   fork at that commit, and `test/fork_cookie_manager_invariant_test.dart`
   fails on an op that takes a webview but does not send or read its id.
   *Why:* a restored backup or a reopened archive signed its sites out.
   *Why partial:* the gate reads the four ops the Dart side scopes today; a
   new scoped op is held only once it takes a `webViewController`.

4. **2026-11-30, this change.** On the shared jar the launch's clear
   (`CookieIsolationEngine.clearUnloaded`) held "no site is loaded" by an
   assert alone, so a release build that broke the turn order would empty a
   loaded site's session. It now keeps the jar, logs an error and passes the
   launch's turn on. *Why:* the model holds the clear to the jar's first
   turn (`Launched_Jar`), but a release build has no assert behind it.
   *Why partial:* the branch is reachable only with asserts off, which
   `flutter test` never runs, so no test drives it; the model's proof that
   the state cannot arise is what holds it.

## Known open gaps

1. A kill within 2 seconds of a cookie write loses that write. Android's
   webview reports no cookie change, so the app cannot commit on each one.

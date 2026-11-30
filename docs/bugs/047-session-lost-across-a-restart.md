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
   write still loses it. Cookies an import or an archive's open queue still
   reach Android's default jar, because the fork's `setCookie` ignores the
   webview it is given (open gap 1).

## Known open gaps

1. The fork's Android `setCookie` writes to `CookieManager.getInstance()`
   whatever `webViewId` it is given, so `ContainerCookieQueue.pushInto`
   (a restored backup, an archive's open) leaves the site's container without
   those cookies. A fork change: route the case through
   `cookieManagerForContainerOf(webViewId)`, and extend
   `test/fork_cookie_manager_invariant_test.dart` to hold every per-jar case.
2. On the shared jar, `CookieIsolationEngine.clearUnloaded` checks that no
   site is loaded only by an assert, which a release build drops.

import 'dart:async';

/// When the cookie jars' pending writes reach disk (PAUSE-023, NOTIF-022).
///
/// Chromium commits cookies about every 30 seconds, and every way Android
/// kills the process (an app update, a swipe from recents, a memory reclaim)
/// takes it while it is away from the foreground. A page keeps setting
/// cookies there: a request in flight lands, a notification or audio site
/// keeps running, a wake reloads pages. So while away the writes are
/// committed every [period], not only once on leaving, and a wake commits
/// before it ends the OS task.
final class CookieCommits {
  CookieCommits({required this.flush, this.period = away});

  /// The longest a write made while away waits for disk.
  static const away = Duration(seconds: 2);

  /// Commits the jars' pending writes.
  final Future<void> Function() flush;
  final Duration period;
  Timer? _ticker;
  Future<void>? _pending;

  /// Whether the writes are being committed every [period].
  bool get following => _ticker != null;

  /// The app left the foreground: commit now and every [period] until [back].
  void leave() {
    unawaited(now());
    _ticker ??= Timer.periodic(period, (_) {
      if (_pending == null) unawaited(now());
    });
  }

  /// The app is in the foreground again.
  void back() {
    _ticker?.cancel();
    _ticker = null;
  }

  /// Commits every write made before this call: a commit already running may
  /// have started before it, so this one starts after that one ends.
  Future<void> now() {
    final next = (_pending ?? Future<void>.value()).then((_) => flush());
    _pending = next;
    return next.whenComplete(() {
      if (identical(_pending, next)) _pending = null;
    });
  }
}

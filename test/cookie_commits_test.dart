import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/cookie_commits.dart';

/// A cookie store whose commits are counted and finish when the test says.
final class _Store {
  int started = 0;
  final List<Completer<void>> _open = [];

  Future<void> flush() {
    started++;
    final done = Completer<void>();
    _open.add(done);
    return done.future;
  }

  void finishAll() {
    for (final c in _open) {
      if (!c.isCompleted) c.complete();
    }
    _open.clear();
  }
}

void main() {
  test('PAUSE-023: leaving commits at once and every period until back', () {
    fakeAsync((time) {
      final store = _Store();
      final commits = CookieCommits(flush: store.flush);

      commits.leave();
      time.flushMicrotasks();
      expect(store.started, 1);
      store.finishAll();

      for (var tick = 1; tick <= 3; tick++) {
        time.elapse(CookieCommits.away);
        expect(store.started, 1 + tick,
            reason: 'a write made while away reaches disk within one period');
        store.finishAll();
      }

      store.finishAll();
      commits.back();
      expect(commits.following, isFalse);
      time.elapse(CookieCommits.away * 3);
      expect(store.started, 4, reason: 'nothing is committed once back');
    });
  });

  test('PAUSE-023: a slow commit is not piled on by the periodic ones', () {
    fakeAsync((time) {
      final store = _Store();
      final commits = CookieCommits(flush: store.flush)..leave();
      time.elapse(CookieCommits.away * 5);
      expect(store.started, 1, reason: 'the first commit is still running');
      store.finishAll();
      time.elapse(CookieCommits.away);
      expect(store.started, 2);
      commits.back();
      store.finishAll();
    });
  });

  test('NOTIF-022: a wake ends after a commit that started after its call',
      () {
    fakeAsync((time) {
      final store = _Store();
      final commits = CookieCommits(flush: store.flush)..leave();
      time.flushMicrotasks();
      expect(store.started, 1);

      var ended = false;
      unawaited(commits.now().then((_) => ended = true));
      time.flushMicrotasks();
      expect(store.started, 1,
          reason: 'the running commit may predate the wake\'s writes');

      store.finishAll();
      time.flushMicrotasks();
      expect(store.started, 2, reason: 'the wake commits after it');
      expect(ended, isFalse);

      store.finishAll();
      time.flushMicrotasks();
      expect(ended, isTrue);
      commits.back();
    });
  });
}

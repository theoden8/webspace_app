import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/runtime_vars.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/utils/concurrency.dart';

/// One notification site as the background wake sees it.
class WakeSite {
  final SiteId siteId;
  final String name;

  const WakeSite({required this.siteId, required this.name});
}

/// How a wake checks a site (NOTIF-016).
enum WakeMode { live, headless }

/// Why a wake does not check a notification site (NOTIF-016). Each one is a
/// case where a headless check could send the site's traffic somewhere the
/// user did not ask for, or could not reach the site's session at all.
enum WakeSkip {
  legacyIsolation('sites share one cookie jar under legacy isolation'),
  localPage('it is an imported page, with nothing to fetch'),
  incognito('an incognito site keeps no session a headless check can use'),
  proxyUnavailable('its proxy cannot be bound'),
  overlayNeedsProxy('it is on an overlay network (onion, I2P) and its route '
      'has no proxy'),
  torDown('it routes through Tor and Tor is not up'),
  proxyConflict('its proxy differs from the one this wake runs under'),
  activationInFlight('a site was opening when the wake came; the next wake '
      'checks it'),
  blockersNotAttached(
      'its DNS or content blocker did not attach to the headless webview'),
  headlessFailed('the headless webview could not be created'),
  appInForeground('the app came back to the foreground during the wake');

  const WakeSkip(this.reason);

  final String reason;
}

/// One site as the host reports it, before the engine decides what the wake
/// does with it.
class WakeCandidate {
  final WakeSite site;

  /// `effectiveNotificationsEnabled`.
  final bool notificationsEnabled;

  /// Loaded with a webview a reload reaches.
  final bool live;

  /// Why a headless check of this site must not run, or null.
  final WakeSkip? headlessBlocked;

  const WakeCandidate({
    required this.site,
    required this.notificationsEnabled,
    required this.live,
    this.headlessBlocked,
  });
}

/// What the wake does with one notification site: check it in [mode], or
/// skip it for [skip].
class WakePlanEntry {
  final WakeSite site;
  final WakeMode? mode;
  final WakeSkip? skip;

  const WakePlanEntry.check(this.site, {required WakeMode this.mode}) : skip = null;
  const WakePlanEntry.skip(this.site, {required WakeSkip this.skip}) : mode = null;
}

class WakePlan {
  final List<WakePlanEntry> entries;

  const WakePlan(this.entries);
}

/// What the wake needs from the app, so the orchestration runs against fakes,
/// over the app's sites of type [S] (the page's `WebViewModel`; a test's
/// `SiteId`).
/// The platform refused to dispose a headless check: the check is ended
/// and its claim on the route given up all the same (NOTIF-021).
final class HeadlessCloseFailure implements Exception {
  const HeadlessCloseFailure(this.message);

  /// The platform's report, as its exception printed it.
  final String message;

  @override
  String toString() => 'HeadlessCloseFailure: $message';
}

abstract class BackgroundWakeHost<S extends Object> {
  /// The runtime's variables the wake's table writes: the checks it runs
  /// and the app on screen, beside the loaded sites it reads.
  RuntimeVars<S> get vars;

  /// The site [siteId] names, as the runtime holds it.
  S siteOf(SiteId siteId);

  /// Whether a check of [site], which runs as [site] itself, may run beside
  /// what runs now: the activation's own `RouteFree` over the running sites
  /// (PROXY-008, TOR-014).
  bool routeFree(S site);

  /// Whether a nested open is in flight, its screen not yet up: its pop
  /// may bring the site on screen back on another route, so a check waits
  /// it out as it does an activation (BUG-037).
  bool get nestedOpening;

  /// The app is back on screen: every check closes, in the proxy rule's
  /// turn, and no other opens.
  void closeAllHeadless();

  /// Every site, in check order. The engine picks the notification sites
  /// ([BackgroundWakeEngine.plan]); the host only reports.
  List<WakeCandidate> wakeCandidates();

  Future<void> reload(SiteId siteId);

  /// Points the process-wide route (Android's proxy override, Tor's exit
  /// country) at [siteId]'s, which nothing running needs another of. False
  /// when it could not be applied, in which case its check does not start.
  Future<bool> applyRoute(SiteId siteId);

  /// Puts back the route the loaded sites need, once the checks are closed.
  void releaseRoute();

  /// [siteId]'s check did not open: the claim its route took goes.
  void leave(SiteId siteId);

  /// Opens [siteId] in a headless webview and starts its load. Null when it
  /// is loading, otherwise why it is not.
  Future<WakeSkip?> openHeadless(SiteId siteId);

  /// Ends [siteId]'s check and gives up its route claim, refused or not; a
  /// refusal is [HeadlessCloseFailure], the wake's [Refused] arm.
  Future<void> closeHeadless(SiteId siteId);

  /// Null once the site's webview, live or headless, is gone.
  bool? isLoading(SiteId siteId);

  Future<String?> title(SiteId siteId);

  /// Whether the site's own page posted a notification at or after [since].
  bool postedSince(SiteId siteId, {required DateTime since});

  Future<void> post({
    required SiteId siteId,
    required String siteName,
    required String body,
  });

  DateTime now();

  Future<void> delay(Duration d);
}

/// The unread count a page shows in its title, when it shows one: the first
/// parenthesised integer, as in "(3) WhatsApp" or "Inbox (12) - Gmail". A
/// trailing plus ("(99+)") reads as its number.
int? unreadCountFromTitle(String? title) {
  if (title == null) return null;
  final m = RegExp(r'\((\d{1,5})\+?\)').firstMatch(title);
  return m == null ? null : int.parse(m.group(1)!);
}

/// A wake posts on a site's behalf only when the site said nothing itself and
/// its unread count rose past a baseline taken while the user could see it.
/// An unknown baseline (first wake after a cold launch) posts nothing: the
/// count may be unread the user already knew about.
bool postsUnreadFallback({
  required int? baseline,
  required int? current,
  required bool sitePosted,
}) =>
    !sitePosted && baseline != null && current != null && current > baseline;

enum WakeSettleKind { loaded, neverLoaded, timedOut, gone }

/// How a site's reload ended inside a wake.
class WakeSettle {
  final WakeSettleKind kind;

  /// Time from the wake's start to the load finishing; [loaded] only.
  final Duration? after;

  const WakeSettle.loaded(Duration this.after) : kind = WakeSettleKind.loaded;
  const WakeSettle.neverLoaded()
      : kind = WakeSettleKind.neverLoaded,
        after = null;
  const WakeSettle.timedOut()
      : kind = WakeSettleKind.timedOut,
        after = null;
  const WakeSettle.gone()
      : kind = WakeSettleKind.gone,
        after = null;

  String describe() => switch (kind) {
        WakeSettleKind.loaded =>
          'loaded in ${(after!.inMilliseconds / 1000).toStringAsFixed(1)}s',
        WakeSettleKind.neverLoaded => 'no load observed',
        WakeSettleKind.timedOut => 'still loading at the deadline',
        WakeSettleKind.gone => 'webview gone',
      };
}

class WakeSiteOutcome {
  final WakeSite site;

  /// How the site was checked; null when it was skipped.
  final WakeMode? mode;
  final WakeSkip? skip;

  /// Null when the site was skipped.
  final WakeSettle? settle;
  final int? baseline;
  final int? current;
  final bool sitePosted;
  final bool fallbackPosted;

  const WakeSiteOutcome({
    required this.site,
    required WakeMode this.mode,
    required WakeSettle this.settle,
    required this.baseline,
    required this.current,
    required this.sitePosted,
    required this.fallbackPosted,
  }) : skip = null;

  const WakeSiteOutcome.skipped(this.site, {required WakeSkip this.skip})
      : mode = null,
        settle = null,
        baseline = null,
        current = null,
        sitePosted = false,
        fallbackPosted = false;
}

class WakeReport {
  final List<WakeSiteOutcome> sites;
  final Duration elapsed;

  const WakeReport({required this.sites, required this.elapsed});

  int get posted => sites.where((s) => s.fallbackPosted).length;

  int count(WakeMode mode) => sites.where((s) => s.mode == mode).length;

  int get skipped => sites.where((s) => s.skip != null).length;
}

/// Background-log lines for one site of a wake. [normal] names the site by
/// its position only, so it can be kept on disk and exported; [sensitive]
/// carries the name that position stands for.
({String normal, String sensitive}) describeWakeSite(
    WakeSiteOutcome o, {required int position, required int count}) {
  final sensitive = 'wake site $position/$count is "${o.site.name}" '
      '(siteId ${o.site.siteId})';
  final skip = o.skip;
  if (skip != null) {
    return (
      normal: 'wake site $position/$count skipped: ${skip.reason}',
      sensitive: sensitive,
    );
  }
  String unread(int? v) => v == null ? '?' : '$v';
  final verdict = o.fallbackPosted
      ? 'posted for it'
      : o.sitePosted
          ? 'page posted itself'
          : 'nothing posted';
  return (
    normal: 'wake site $position/$count (${o.mode!.name}): '
        '${o.settle!.describe()}, '
        'unread ${unread(o.baseline)} -> ${unread(o.current)}, $verdict',
    sensitive: sensitive,
  );
}

/// The OS task a wake runs in, and so the latest its pages stay open to post
/// what they missed (NOTIF-013): counted from the wake's start, and short of
/// the task's own limit by the startup and closes around it.
enum WakeTask {
  /// `BGAppRefreshTask`, which iOS ends at about 30 s. The worst case the
  /// wake had when it closed pages 3 s after a load at the 20 s deadline.
  iosRefresh(Duration(seconds: 23)),

  /// The `WorkManager` worker, which waits 60 s for Dart in a running engine
  /// (`REFRESH_TIMEOUT_MS` in `NotificationRefreshWorker.kt`).
  androidWorker(Duration(seconds: 45));

  const WakeTask(this.budget);

  final Duration budget;
}

/// NOTIF-013 / NOTIF-014 / NOTIF-016: a background wake (iOS
/// `BGAppRefreshTask`, the Android `WorkManager`) checks every notification
/// site, reloading a live webview in place and opening any other site in a
/// headless webview, keeps those pages open [afterLoad] past their loads so
/// their own JS can catch up and post, then posts on behalf of any site that
/// stayed silent while its unread count rose.
///
/// Returning is what ends the OS task.
class BackgroundWakeEngine<S extends Object> {
  BackgroundWakeEngine({
    required this.task,
    this.settleDeadline = const Duration(seconds: 20),
    this.afterLoad = const Duration(seconds: 15),
    this.poll = const Duration(milliseconds: 500),
  }) : assert(task.budget > settleDeadline,
            'a page whose load settles at the deadline still gets time to post');

  final WakeTask task;

  /// Longest the wake waits for loads to finish, inside [task]'s budget.
  final Duration settleDeadline;

  /// How long the pages stay open once their loads have settled, never past
  /// [task]'s budget. A device's ntfy page posted what it had missed about
  /// 5 s after its load.
  final Duration afterLoad;

  final Duration poll;

  final Map<SiteId, int> _baselines = {};

  /// Record what the user could see. Called when the app leaves the screen,
  /// and after every wake so one rise posts once.
  void noteBaseline(SiteId siteId, {required String? title}) {
    final count = unreadCountFromTitle(title);
    if (count == null) {
      _baselines.remove(siteId);
    } else {
      _baselines[siteId] = count;
    }
  }

  int? baseline(SiteId siteId) => _baselines[siteId];

  void forget(Set<SiteId> liveSiteIds) =>
      _baselines.removeWhere((id, _) => !liveSiteIds.contains(id));

  /// The baselines of [siteIds], for a store that keeps them past the
  /// process.
  Map<SiteId, int> baselinesOf(Set<SiteId> siteIds) => {
        for (final e in _baselines.entries)
          if (siteIds.contains(e.key)) e.key: e.value,
      };

  /// Restores what a store kept. A baseline already taken in this process is
  /// newer and wins.
  void restoreBaselines(Map<SiteId, int> kept) {
    for (final e in kept.entries) {
      _baselines.putIfAbsent(e.key, () => e.value);
    }
  }

  /// Which sites a wake checks and how (NOTIF-016): every site with
  /// notifications on, live or not. Only a reason in [WakeSkip] keeps one
  /// out, and the plan says which; whether a headless one may run beside
  /// what runs is asked as its check opens ([wakeTable]).
  static WakePlan plan(List<WakeCandidate> candidates) => WakePlan([
    for (final c in candidates)
      if (!c.notificationsEnabled)
        ...const <WakePlanEntry>[]
      else if (c.live)
        WakePlanEntry.check(c.site, mode: WakeMode.live)
      else if (c.headlessBlocked != null)
        WakePlanEntry.skip(c.site, skip: c.headlessBlocked!)
      else
        WakePlanEntry.check(c.site, mode: WakeMode.headless),
  ]);

  _WakeTable<S> get _table => _WakeTable.of<S>();

  /// The table a wake runs from, printed into the model.
  StepTable<WakeFlow<S>, WakePlace> get table => _table.table;

  final SingleFlight<(), WakeReport> _flight = SingleFlight();
  bool _waking = false;

  /// Whether a wake is under way: the model's `"wake" \in Kinds`, set once
  /// its input has run.
  bool get waking => _waking;

  /// Runs one wake and reports what each site did. Every headless webview it
  /// opened is closed before it returns, however it returns. A wake asked
  /// for while one runs joins it: one at a time. [since] is when the OS task
  /// began, when work before the wake (Tor coming up, TOR-006) spent part of
  /// [task]'s budget; the wake keeps to what is left.
  Future<WakeReport> wake(BackgroundWakeHost<S> host, {DateTime? since}) =>
      _flight.run((), call: () => _wake(host, since: since));

  Future<WakeReport> _wake(BackgroundWakeHost<S> host,
      {required DateTime? since}) async {
    final candidates = host.wakeCandidates();
    final flow = WakeFlow<S>(this, host: host)
      ..candidates = candidates
      ..plan = plan(candidates)
      ..started = since ?? host.now();
    final c = StepContext(flow);
    final next = table.runInput(c, from: WakePlace.wake);
    _waking = true;
    try {
      await table.run(c, from: next);
    } finally {
      try {
        // A failed step leaves its checks open: the table closes them.
        // A step that failed leaves its checks open: the table closes them,
        // and a close the platform refuses goes on to the rest (NOTIF-021).
        if (flow.report == null && host.vars.headless.value.isNotEmpty) {
          _table.closeFirst(c);
          await table.run(c, from: WakePlace.wClose);
        }
        assert(host.vars.headless.value.isEmpty,
            'NOTIF-021: a wake leaves no headless check running');
      } finally {
        _waking = false;
      }
    }
    return flow.report!;
  }

  /// The app left the screen (`background`) or came back (`foreground`):
  /// the inputs of the wake's table that the app's lifecycle makes.
  void background(BackgroundWakeHost<S> host) =>
      table.runInput(StepContext(WakeFlow<S>(this, host: host)), from: WakePlace.background);

  void foreground(BackgroundWakeHost<S> host) =>
      table.runInput(StepContext(WakeFlow<S>(this, host: host)), from: WakePlace.foreground);

  /// Between the opens and the closes: the live sites reloaded, every check
  /// settled and held open, the titles read and the fallback posts made.
  Future<void> _middle(WakeFlow<S> w) async {
    final host = w.host;
    final plan = w.plan!;
    for (final e in plan.entries) {
      if (e.mode != WakeMode.live) continue;
      await host.reload(e.site.siteId);
      w.checked.add(e);
      w.issuedAt[e.site.siteId] = host.now();
    }
    final settle = await _awaitSettled(host,
        sites: w.checked, started: w.started, issuedAt: w.issuedAt);
    await _holdOpen(w);

    final outcomes = <WakeSiteOutcome>[];
    for (final e in plan.entries) {
      final s = e.site;
      final skip = e.skip ?? w.skipped[s.siteId];
      if (skip != null) {
        outcomes.add(WakeSiteOutcome.skipped(s, skip: skip));
        continue;
      }
      final title = await host.title(s.siteId);
      final baseline = _baselines[s.siteId];
      final current = unreadCountFromTitle(title);
      final sitePosted = host.postedSince(s.siteId, since: w.started);
      final fallback = postsUnreadFallback(
        baseline: baseline,
        current: current,
        sitePosted: sitePosted,
      );
      if (fallback) {
        await host.post(siteId: s.siteId, siteName: s.name, body: title!);
      }
      outcomes.add(WakeSiteOutcome(
        site: s,
        mode: e.mode!,
        settle: settle[s.siteId]!,
        baseline: baseline,
        current: current,
        sitePosted: sitePosted,
        fallbackPosted: fallback,
      ));
      noteBaseline(s.siteId, title: title);
    }
    w.report =
        WakeReport(sites: outcomes, elapsed: host.now().difference(w.started));
  }

  /// Keeps the checked pages open, their JS running, [afterLoad] past their
  /// settle or until [task]'s budget is spent, whichever comes first: a page
  /// posts what it missed once it has caught up with its server, which comes
  /// after its load. Ends sooner once none of them is there: a webview gone,
  /// or the app back on screen, which closes the headless ones.
  Future<void> _holdOpen(WakeFlow<S> w) async {
    final host = w.host;
    final afterSettle = host.now().add(afterLoad);
    final cap = w.started.add(task.budget);
    final end = afterSettle.isBefore(cap) ? afterSettle : cap;
    while (host.now().isBefore(end) &&
        w.checked.any((e) => host.isLoading(e.site.siteId) != null)) {
      final left = end.difference(host.now());
      await host.delay(left < poll ? left : poll);
    }
  }

  /// A load is settled once it has been seen to start and then stop, or once
  /// it never started within a second of being issued (a reload the engine
  /// refused, or one that finished before the first poll).
  Future<Map<SiteId, WakeSettle>> _awaitSettled(
    BackgroundWakeHost<S> host, {
    required List<WakePlanEntry> sites,
    required DateTime started,
    required Map<SiteId, DateTime> issuedAt,
  }) async {
    final seenLoading = <SiteId>{};
    final settledAt = <SiteId, Duration>{};
    final deadline = started.add(settleDeadline);
    while (true) {
      var pending = false;
      final now = host.now();
      final state = <SiteId, WakeSettle>{};
      for (final s in sites) {
        final id = s.site.siteId;
        final loading = host.isLoading(id);
        if (loading == null) {
          state[id] = const WakeSettle.gone();
        } else if (loading) {
          seenLoading.add(id);
          settledAt.remove(id);
          pending = true;
          state[id] = const WakeSettle.timedOut();
        } else if (seenLoading.contains(id)) {
          state[id] = WakeSettle.loaded(
              settledAt.putIfAbsent(id, () => now.difference(started)));
        } else if (now.isBefore(
            issuedAt[id]!.add(const Duration(seconds: 1)))) {
          pending = true;
          state[id] = const WakeSettle.timedOut();
        } else {
          state[id] = const WakeSettle.neverLoaded();
        }
      }
      if (!pending || !host.now().isBefore(deadline)) return state;
      await host.delay(poll);
    }
  }
}

/// The places a wake waits at, as `activation.tla` names them: the inputs
/// (a wake, the app leaving the screen and coming back), each check's ask,
/// route and open, the reloads and reads between, and each check's close.
enum WakePlace {
  wake,
  background,
  foreground,
  wAsk,
  wApply,
  wOpen,
  wMiddle,
  wClose,
  wCloseNext,
  done,
}

/// What a wake's steps run against: the engine, the host, the plan its
/// input made and what the wake found on its way.
final class WakeFlow<S extends Object> {
  WakeFlow(this.engine, {required this.host});

  final BackgroundWakeEngine<S> engine;
  final BackgroundWakeHost<S> host;

  /// Every listed site as the host reported it, which the plan was made
  /// from.
  List<WakeCandidate> candidates = const [];

  /// What the wake checks and how, made before its input runs.
  WakePlan? plan;
  late final DateTime started;
  final Map<SiteId, WakeSkip> skipped = {};
  final List<WakePlanEntry> checked = [];
  final Map<SiteId, DateTime> issuedAt = {};

  /// Whether a check applied its route, which the wake puts back at its
  /// end, and what the last route apply and open answered.
  bool routed = false;
  bool applied = false;
  WakeSkip? refused;

  WakeReport? report;

  /// Each entry by the site the wake took for it: a site an import lists
  /// again under its id mid-wake is still the one the wake holds.
  late final Map<S, WakePlanEntry> _bySite = Map.identity()
    ..addEntries([
      for (final e in plan!.entries) MapEntry(host.siteOf(e.site.siteId), e),
    ]);

  /// The entry the plan made for [site].
  WakePlanEntry entryOf(S site) => _bySite[site]!;
}

/// What a wake's steps reach of their flow ([wakeTable]'s `wake` port):
/// the plan's entries, the record of what each check came to, and the
/// host's calls on a check, each by the site the step names.
final class WakeCalls<S extends Object> {
  WakeCalls(this._w);

  final WakeFlow<S> _w;

  SiteId _id(S site) => _w.entryOf(site).site.siteId;

  /// The notification sites the plan checks headless.
  List<S> get offline => [
    for (final MapEntry(key: site, value: e) in _w._bySite.entries)
      if (e.mode == WakeMode.headless) site,
  ];

  /// What the plan was made from, by site: the model's `Listed`,
  /// `Notified`, `Unwakeable` (a [WakeSkip] other than the shared jar's) and
  /// `Containers` (no site kept out for the shared jar) as the input found
  /// them.
  List<S> _candidates(bool Function(WakeCandidate c) where) => [
    for (final c in _w.candidates)
      if (where(c)) _w.host.siteOf(c.site.siteId),
  ];
  List<S> get listed => _candidates((_) => true);
  List<S> get notified => _candidates((c) => c.notificationsEnabled);
  List<S> get unwakeable => _candidates(
    (c) => !{null, WakeSkip.legacyIsolation}.contains(c.headlessBlocked),
  );
  bool get containers => !_w.candidates.any(
    (c) => c.headlessBlocked == WakeSkip.legacyIsolation,
  );

  bool routeFree(S site) => _w.host.routeFree(site);

  bool get nestedOpening => _w.host.nestedOpening;

  /// The last route apply did not take.
  bool get refused => !_w.applied;

  /// Why the last open was refused, if it was.
  WakeSkip? get openRefused => _w.refused;

  void skip(S site, {required WakeSkip why}) => _w.skipped[_id(site)] = why;

  void checked(S site) {
    final e = _w.entryOf(site);
    _w.checked.add(e);
    _w.issuedAt[e.site.siteId] = _w.host.now();
  }

  Future<void> applyRoute(S site) async {
    _w.routed = true;
    _w.applied = await _w.host.applyRoute(_id(site));
  }

  Future<void> open(S site) async =>
      _w.refused = await _w.host.openHeadless(_id(site));

  void leave(S site) => _w.host.leave(_id(site));

  Future<void> close(S site) => _w.host.closeHeadless(_id(site));

  void closeAll() => _w.host.closeAllHeadless();

  Future<void> middle() => _w.engine._middle(_w);

  /// The route the loaded sites need, back once a check applied its own,
  /// unless the app came back ([fore]).
  void release({required bool fore}) {
    if (_w.routed && !fore) _w.host.releaseRoute();
  }
}

/// A background wake as a step table (NOTIF-013, NOTIF-014, NOTIF-016),
/// printed into `activation.tla`: the checks it runs headless are running
/// sites (`headless`), so the proxy rules range over them as over the
/// loaded sites and a nested screen. Each check asks the activation's
/// `RouteFree` and claims its place before its route and open await, so a
/// preload that lands meanwhile sees it; it leaves at its close, or at once
/// when the app comes back to the screen.
StepTable<WakeFlow<S>, WakePlace> wakeTable<S extends Object>() =>
    _WakeTable.of<S>().table;

/// What a wake's check asks before it opens ([WakePlace.wAsk]), each a
/// reason to skip its site: the app back on screen, an activation or a
/// nested open in flight, a route the running sites do not leave free.
typedef WakeAsks<S extends Object> = ({
  Expr<bool, WakeFlow<S>> fore,
  Expr<bool, WakeFlow<S>> activating,
  Expr<bool, WakeFlow<S>> nestedOpening,
  Expr<bool, WakeFlow<S>> routeFree,
});

WakeAsks<S> wakeAsks<S extends Object>() => _WakeTable.of<S>().asks;

final class _WakeTable<S extends Object> {
  _WakeTable._();

  /// One per site type, so every engine runs the table the model prints
  /// and a test plants a mistake over.
  static _WakeTable<S> of<S extends Object>() {
    if (_bySite[S] case final _WakeTable<S> made) return made;
    final made = _WakeTable<S>._();
    _bySite[S] = made;
    return made;
  }

  static final _bySite = <Type, _WakeTable<Object>>{};

  late final _kind = Field<FlowKind, WakeFlow<S>>(FlowField.kind);
  late final _site = Field<S, WakeFlow<S>>(FlowField.site);
  late final _checks = Field<List<S>, WakeFlow<S>>(FlowField.checks);

  late final _loaded = Mutable<Iterable<S>, WakeFlow<S>>.over(
    ModelVar.loaded,
    of: (w) => w.host.vars.loaded,
  );
  late final _headless = Mutable<Iterable<S>, WakeFlow<S>>.over(
    ModelVar.headless,
    of: (w) => w.host.vars.headless,
  );
  /// The app goes to the background and the OS wakes it: always in the
  /// code, in the configs that follow it in the model (`Waking`).
  late final _wakes = Constant<bool, WakeFlow<S>>(
    ModelConst.waking,
    read: (_) => true,
  ).value;
  late final _fore = Mutable<bool, WakeFlow<S>>.over(
    ModelVar.fore,
    of: (w) => w.host.vars.fore,
  );
  late final _marker = Mutable<ActivationMarker<S>?, WakeFlow<S>>.over(
    ModelVar.marker,
    of: (w) => w.host.vars.marker,
  );
  late final _noMarker = Expr.constant<ActivationMarker<S>?, WakeFlow<S>>(
    null,
    tla: 'NoMarker',
  );

  late final _yes = Expr.constant<bool, WakeFlow<S>>(true);
  late final _no = Expr.constant<bool, WakeFlow<S>>(false);

  /// What the wake's steps do beyond the model's variables: the plan's
  /// entries, the record of what each check came to, and the host's calls
  /// that route, open and close the checks. None of it is a variable of
  /// the model: the steps write `headless` and `fore` themselves, and the
  /// proxy rule has its own model (`process_route.tla`).
  late final _calls = Port<WakeCalls<S>, WakeFlow<S>>(
    'wake',
    reads: const {},
    changes: const {},
    of: WakeCalls.new,
  );

  /// Whether a wake runs already, which the model reads off every flow.
  late final _running = Port<bool, WakeFlow<S>>(
    'waking',
    reads: {ModelVar.fl},
    changes: const {},
    of: (w) => w.engine.waking,
  );

  /// A nested open in flight: the model's `"nested" \in Kinds`.
  late final _nestedOpening = Expr.inFlight<WakeFlow<S>>(
    FlowKind.nested,
    run: (c) => _calls.from(c).nestedOpening,
  );

  /// One wake at a time: the model's `"wake" \in Kinds`.
  late final _waking = Expr.inFlight<WakeFlow<S>>(
    FlowKind.wake,
    run: _running.from,
  );

  /// The notification sites the wake checks headless (NOTIF-016): under
  /// containers, every listed one with no webview and nothing that keeps it
  /// out; under the shared jar, none (legacyIsolation).
  late final _offlineSites = Port<List<S>, WakeFlow<S>>(
    'offline',
    reads: {ModelVar.loaded},
    changes: const {},
    of: (w) => WakeCalls(w).offline,
  );
  late final _containers = Constant<bool, WakeFlow<S>>(
    ModelConst.containers,
    read: (w) => WakeCalls(w).containers,
  ).value;
  late final _notified = Constant<Iterable<S>, WakeFlow<S>>(
    ModelConst.notified,
    read: (w) => WakeCalls(w).notified,
  ).value;
  late final _unwakeable = Constant<Iterable<S>, WakeFlow<S>>(
    ModelConst.unwakeable,
    read: (w) => WakeCalls(w).unwakeable,
  ).value;
  late final _listed = Expr.base<Iterable<S>, WakeFlow<S>>(
    BaseOp.listed,
    args: const [],
    run: (c) => _calls.from(c).listed,
  );
  late final _offline = Expr.checked<S, S, WakeFlow<S>>(
    rule: _notified
        .intersect(_listed)
        .less(_unwakeable)
        .less(_loaded.value)
        .onlyWhile(_containers),
    run: _offlineSites.from,
    key: (s) => s,
    why: 'NOTIF-016: a wake checks headless every listed notification site '
        'with no webview that no skip keeps out',
  );

  late final _eachCheck = Pick<S, WakeFlow<S>>(_checks.value);
  late final _chosen = _eachCheck.it;

  /// Whether [s] may run beside what runs: the activation's `RouteFree`,
  /// the one rule of the proxy and the Tor exit (PROXY-008, TOR-014).
  late final WakeAsks<S> asks = (
    fore: _fore.value,
    activating: _marker.value.neq(_noMarker),
    nestedOpening: _nestedOpening,
    routeFree: _routeFree(_chosen),
  );

  Expr<bool, WakeFlow<S>> _routeFree(Expr<S, WakeFlow<S>> s) =>
      ModelDef.routeFree.over(
        [s],
        run: (c) => _calls.from(c).routeFree(s.run(c)),
      );

  late final _refused = Expr.ofConstant<bool, WakeFlow<S>>(
    ModelConst.proxyRefused,
    run: (c) => _calls.from(c).refused,
  );
  late final _openRefused = Expr.ofConstant<bool, WakeFlow<S>>(
    ModelConst.headlessOpenRefuses,
    run: (c) => _calls.from(c).openRefused != null,
  );

  /// Where a wake goes once a check is placed or passed over: the next
  /// check, or the reloads and reads once none is left.
  Expr<WakePlace, WakeFlow<S>> _onward(Expr<Iterable<S>, WakeFlow<S>> left) =>
      Expr.choose(
        when: left.isEmpty,
        then: to(WakePlace.wMiddle),
        otherwise: to(WakePlace.wAsk),
      );

  late final _leaving = Act.of([
    _headless.becomes(_headless.value.without(_site.value)),
  ], then: (c) => _calls.from(c).leave(_site.of(c)));

  late final table = StepTable<WakeFlow<S>, WakePlace>(
    WakePlace.values,
    ending: {WakePlace.done},
    vars: [_loaded, _headless, _fore, _marker],
    at: (place) => switch (place) {
      // The OS wakes the app in the background (NOTIF-016): the live
      // notification sites reload where they are, the rest are checked
      // headless, one wake at a time.
      WakePlace.wake => Step.input(
        ActivationStep.wake,
        enabled: _wakes & ~_fore.value & ~_waking,
        otherwise: Otherwise(
          StepOutcome.none,
          then: [
            _kind.becomes(Expr.constant(FlowKind.wake)),
            _checks.becomes(_offline),
          ],
          next: _onward(_offline),
        ),
      ),
      // The app leaves the screen; a wake may come.
      WakePlace.background => Step.input(
        ActivationStep.background,
        enabled: _wakes & _fore.value,
        otherwise: Otherwise(
          StepOutcome.none,
          then: [Act.of([_fore.becomes(_no)])],
          next: to(WakePlace.done),
        ),
      ),
      // The app is back: every check closes at once, in the proxy rule's
      // turn (ProcessRoute.vacate), and no other opens. A webview the user
      // opens next waits for that turn before its first load, so nothing
      // it loads meets a check still running.
      WakePlace.foreground => Step.input(
        ActivationStep.foreground,
        enabled: _wakes & ~_fore.value,
        otherwise: Otherwise(
          StepOutcome.none,
          then: [
            Act.of([
              _fore.becomes(_yes),
              _headless.becomes(Expr.none()),
            ], then: (c) => _calls.from(c).closeAll()),
          ],
          next: to(WakePlace.done),
        ),
      ),
      // A check runs only beside what may run with it, and as a preload
      // does, never beside an activation in flight, whose plan ran before
      // the check was there; one that may takes its place among the
      // running sites before its first await.
      WakePlace.wAsk => Step(
        ActivationStep.wakeAsk,
        holds: null,
        pick: _eachCheck,
        site: _chosen,
        branches: [
          Branch(
            StepOutcome.skip,
            when:
                asks.fore |
                asks.activating |
                asks.nestedOpening |
                ~asks.routeFree,
            then: [
              Note(
                (c) => _calls.from(c).skip(
                  _chosen.run(c),
                  why: _fore.value.run(c)
                      ? WakeSkip.appInForeground
                      : _marker.value.run(c) != null ||
                            _nestedOpening.run(c)
                      ? WakeSkip.activationInFlight
                      : WakeSkip.proxyConflict,
                ),
              ),
              _checks.becomes(_checks.value.without(_chosen)),
            ],
            next: _onward(_checks.value.without(_chosen)),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.go,
          then: [
            _site.becomes(_chosen),
            _checks.becomes(_checks.value.without(_chosen)),
            Act.of([_headless.becomes(_headless.value.union(_chosen.asSet))]),
          ],
          next: to(WakePlace.wApply),
        ),
      ),
      // The route the check runs on put in force: nothing running needs
      // another (it asked), so this moves the rule under nobody.
      WakePlace.wApply => Step(
        ActivationStep.wakeApplyReply,
        holds: null,
        site: _site.value,
        call: Call.on(
          _calls,
          run: (c) => c.api.applyRoute(_site.of(c)),
          writes: const [],
        ),
        branches: [
          Branch(
            StepOutcome.bail,
            when: _refused,
            then: [
              Note(
                (c) => _calls.from(c).skip(_site.of(c), why: WakeSkip.proxyUnavailable),
              ),
              _leaving,
            ],
            next: _onward(_checks.value),
          ),
        ],
        otherwise: Otherwise(StepOutcome.go, then: [], next: to(WakePlace.wOpen)),
      ),
      // The headless webview is up and loading, or was refused; one the app
      // came back over is closed by the host and never counts.
      WakePlace.wOpen => Step(
        ActivationStep.wakeOpenReply,
        holds: null,
        site: _site.value,
        call: Call.on(
          _calls,
          run: (c) => c.api.open(_site.of(c)),
          writes: const [],
        ),
        branches: [
          Branch(
            StepOutcome.skip,
            when: _openRefused | _fore.value,
            then: [
              Note(
                (c) {
                  final w = _calls.from(c);
                  w.skip(_site.of(c), why: w.openRefused ?? WakeSkip.appInForeground);
                },
              ),
              _leaving,
            ],
            next: _onward(_checks.value),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.go,
          then: [
            Note((c) => _calls.from(c).checked(_site.of(c))),
          ],
          next: _onward(_checks.value),
        ),
      ),
      // The live sites reloaded, every check settled and read, the fallback
      // posts made (NOTIF-013, NOTIF-014): nothing the model holds. The
      // first check still open is the one to close.
      WakePlace.wMiddle => Step(
        ActivationStep.wakeMiddle,
        holds: null,
        call: Call.on(_calls, run: (c) => c.api.middle(), writes: const []),
        branches: [
          Branch(
            StepOutcome.end,
            when: _headless.value.isEmpty,
            then: [_release],
            next: to(WakePlace.done),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.go,
          pick: _eachOpen,
          then: [_site.becomes(_eachOpen.it)],
          next: to(WakePlace.wClose),
        ),
      ),
      // Each check disposed, then gone from the running sites; the route
      // the loaded sites need comes back once the last is. One the app's
      // return closed meanwhile is gone already.
      // Each check disposed, or its dispose refused, then gone from the
      // running sites either way: its route claim leaves with it
      // (ProcessRoute.vacate), so a refusal goes on to the rest (NOTIF-021).
      WakePlace.wClose => Step(
        ActivationStep.wakeCloseReply,
        holds: null,
        site: _site.value,
        call: Call.on(
          _calls,
          run: (c) => c.api.close(_site.of(c)),
          writes: const [],
        ),
        branches: const [],
        refused: Refused(
          refusal: const Refusal<HeadlessCloseFailure>(),
          when: Expr.ofConstant(ModelConst.headlessCloseRefuses, run: (_) => true),
          then: [Act.of([_headless.becomes(_headless.value.without(_site.value))])],
          next: to(WakePlace.wCloseNext),
        ),
        otherwise: Otherwise(
          StepOutcome.go,
          then: [Act.of([_headless.becomes(_headless.value.without(_site.value))])],
          next: to(WakePlace.wCloseNext),
        ),
      ),
      // The route the loaded sites need comes back once the last check is
      // gone; one the app's return closed meanwhile is gone already.
      WakePlace.wCloseNext => Step(
        ActivationStep.wakeCloseNext,
        holds: null,
        branches: [
          Branch(
            StepOutcome.end,
            when: _headless.value.isEmpty,
            then: [_release],
            next: to(WakePlace.done),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.more,
          pick: _eachOpen,
          then: [_site.becomes(_eachOpen.it)],
          next: to(WakePlace.wClose),
        ),
      ),
      WakePlace.done => const Leaves(),
    },
  );

  late final _eachOpen = Pick<S, WakeFlow<S>>(_headless.value);

  /// The route the loaded sites need put back once a check applied its
  /// own, unless the app came back: its return closed the checks in the
  /// rule's turn, and the site the user opens next takes the rule.
  /// Points the close at the first check still open, for a wake whose
  /// step failed before it reached its closes.
  void closeFirst(StepContext<WakeFlow<S>> c) => _site
      .becomes(
        Expr.chosen(
          among: _eachOpen.it,
          run: (c) => _headless.value.run(c).first,
        ),
      )
      .run(c);

  late final _release = Note<WakeFlow<S>>(
    (c) => _calls.from(c).release(fore: _fore.value.run(c)),
    reads: _fore.value.reads,
  );

}

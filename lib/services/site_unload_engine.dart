import 'package:webspace/services/activation_step.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/cookie_isolation.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/isolation.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/nav_capture.dart';
import 'package:webspace/services/runtime_vars.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/engine_site.dart';
import 'package:webspace/services/step_table.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/proxy_conflict_engine.dart';
import 'package:webspace/services/site_lifecycle_promotion_engine.dart';
import 'package:webspace/services/site_retention_priority.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/warm_tabs.dart';
export 'package:webspace/services/warm_tabs.dart' show WarmLimits, kWarmLimits;
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';

/// Default cap on concurrently loaded webviews. Keeps memory bounded when
/// container mode lets sites stay resident across webspace switches; without
/// it, a heavy user could accumulate dozens of live native webviews.
const int kMaxLoadedSites = 20;

/// Why a loaded site leaves the loaded set, short of being deleted. The label
/// is what the background log names (DEVTOOLS-012).
enum UnloadReason {
  domainConflict('domain conflict'),
  proxyMismatch('proxy mismatch'),
  torExitMismatch('Tor exit-country mismatch'),
  loadedSiteCap('loaded-site cap'),
  memoryPressure('memory pressure'),
  webspaceSwitch('webspace switch'),

  /// An always-open-home or incognito site sent back to its home page: by a
  /// shortcut launch, or before a link opens in it (LIR-011).
  homeReset('home reset'),

  /// A site whose pinned certificate the user stopped trusting: its webview
  /// goes so its next load handshakes again (ISO-002).
  trustRevoked('certificate trust revoked');

  const UnloadReason(this.label);

  final String label;

  /// Whether the back stack is saved for the next activation (PAUSE-007).
  bool get keepsNavState => switch (this) {
    UnloadReason.domainConflict ||
    UnloadReason.proxyMismatch ||
    UnloadReason.torExitMismatch ||
    UnloadReason.loadedSiteCap ||
    UnloadReason.memoryPressure ||
    UnloadReason.webspaceSwitch => true,
    // It goes back to its home page, which is the point (always-open-home).
    UnloadReason.homeReset => false,
    // What it remembered of the revoked host's session is wiped too.
    UnloadReason.trustRevoked => false,
  };

  /// Whether the plan chose the site rather than being bound to unload it:
  /// retention priority's picks, a webspace switch's (WEBSPACE-013), a home
  /// reset's and a revoke's.
  /// A choice spares the site on screen and an activation's target when it
  /// is made, and backs off if its site has become one of them by the time
  /// it would be disposed (PAUSE-006, BUG-033).
  bool get chosen => switch (this) {
    UnloadReason.loadedSiteCap ||
    UnloadReason.memoryPressure ||
    UnloadReason.webspaceSwitch ||
    UnloadReason.homeReset ||
    UnloadReason.trustRevoked => true,
    UnloadReason.domainConflict ||
    UnloadReason.proxyMismatch ||
    UnloadReason.torExitMismatch => false,
  };

  /// An unload the user did not ask for and will notice logs as a warning.
  LogLevel get logLevel => switch (this) {
    UnloadReason.domainConflict ||
    UnloadReason.proxyMismatch ||
    UnloadReason.torExitMismatch ||
    UnloadReason.memoryPressure => LogLevel.warning,
    UnloadReason.loadedSiteCap ||
    UnloadReason.webspaceSwitch ||
    UnloadReason.homeReset ||
    UnloadReason.trustRevoked => LogLevel.info,
  };
}

/// What [SiteUnloadEngine.unloadFlow] reads and writes on the page.
abstract interface class SiteUnloadHost implements SitesById {
  List<EngineSite> get models;

  /// The runtime's variables: the loaded sites, which an unload's dispose
  /// takes its site out of, and the site on screen and the activation in
  /// flight, which say whether a site may go.
  RuntimeVars<SiteId> get vars;

  /// Under containers each site's jar is its own; the legacy engine's sites
  /// share one, which an unload captures from in its turn.
  Isolation get isolation;

  /// A capture of the listed [site]'s back stack for its next activation;
  /// null when it keeps none, or when [site] has left the list since the
  /// plan was made.
  NavCapture? beginNavCapture(SiteId site);

  /// [site] left the loaded set; a site no longer listed is not noted.
  void noteUnloaded(SiteId site, {required UnloadReason reason});

  /// How hard the site at [index] is to evict, read again when an unload
  /// [UnloadReason.chosen] reaches its dispose.
  SiteRetentionPriority priorityOf(int index);
}

/// What [SiteUnloadEngine.plan] reads beyond what an unload needs.
/// How many sites may stay loaded, and how many of those resident before
/// the proactive cache clear; a test runs smaller ones so its few sites
/// reach them (`MaxLoaded`, `MaxResident`).
typedef ResidencyCaps = ({int loaded, int resident});

/// The caps a device runs with.
const ResidencyCaps kResidencyCaps = (
  loaded: kMaxLoadedSites,
  resident: kMaxResidentSites,
);

/// What each slot runs as, row-aligned with the sites it was read from
/// (LIR-024): a slot showing a hosted tab reads as its host. Only [of] makes
/// one, so an engine handed the sites where it wants the slots does not
/// compile.
extension type const SlotIdentities._(List<EngineSite> _slots)
    implements List<EngineSite> {
  SlotIdentities.of(List<EngineSite> sites)
      : this._([for (final m in sites) m.runningIdentity]);
}

abstract interface class ResidencyHost implements SiteUnloadHost {
  ResidencyCaps get caps;

  /// Whether an activation flow of [kind] is in flight: a tap or a preload
  /// is about to add a site to the loaded ones (TAB-024).
  bool flowInFlight(FlowKind kind);

  /// How many warm tabs a slot keeps (TAB-023); a test runs smaller ones.
  WarmLimits get warmLimits;

  SlotIdentities identities();

  ProxyTopology get proxyTopology;

  /// Whether a Tor runtime exists here, so loaded sites can disagree about
  /// its exit country (TOR-014).
  bool get torAvailable;
}

/// What can change which sites stay loaded. [SiteUnloadEngine.plan] answers
/// every kind in one switch, so a new event is a case it must handle.
sealed class ResidencyEvent {
  const ResidencyEvent();
}

/// [target] is about to be shown: the loaded sites it conflicts with go
/// (ISO-001, PROXY-008, TOR-014), then whatever the loaded-site cap and the
/// resident cap take (PAUSE-012).
final class Activating extends ResidencyEvent {
  const Activating(this.target);

  final int target;
}

/// The selected webspace changed, and stopped showing the sites at
/// [leaving]. Only a shared cookie jar unloads for it (CONT-003), and only
/// the ones that may go (WEBSPACE-013).
final class WebspaceSwitched extends ResidencyEvent {
  const WebspaceSwitched({required this.leaving});

  final Set<int> leaving;
}

/// A setting changed under loaded sites: the first Tor site in [order]
/// decides the exit pin, and the loaded Tor sites that want another go
/// before it is put in force (TOR-014).
final class TorExitSettled extends ResidencyEvent {
  const TorExitSettled(this.order);

  final Iterable<int> order;
}

/// A nested screen is about to run as [target] under its proxy, which
/// loaded sites contending for the same proxy cannot share (SEC-004).
final class NestedOpening extends ResidencyEvent {
  const NestedOpening(this.target);

  final int target;
}

/// The slot at [slot] now runs as another site, or its own proxy or Tor
/// exit changed in its settings, so its route may have moved under the
/// sites it shares a rule with (LIR-024, PROXY-008, TOR-014). Off screen,
/// the slot gives way itself where its route would take the site on screen.
final class SlotIdentityChanged extends ResidencyEvent {
  const SlotIdentityChanged(this.slot);

  final int slot;
}

/// What a [ResidencyEvent] does to the loaded sites. Sites rather than
/// positions: a delete can shift the list while the plan runs.
final class ResidencyPlan {
  const ResidencyPlan({
    this.unloads = const [],
    this.cacheClears = const [],
    this.warmDrops = const [],
  });

  /// In the order they run.
  final List<({EngineSite site, UnloadReason reason})> unloads;

  /// Resident sites whose cache is cleared once the unloads ran.
  final List<EngineSite> cacheClears;

  /// Warm views the loaded-site cap lets go of before any site, in the plan's
  /// own turn (TAB-024).
  final List<WarmUnit> warmDrops;

  bool get isEmpty => unloads.isEmpty && cacheClears.isEmpty && warmDrops.isEmpty;
}

/// A warm view, by its site and its tab (TAB-023).
typedef WarmUnit = (EngineSite, TabId);

/// How the host scopes a proxy, which decides who contends for it when a
/// site with another proxy activates (PROXY-008, PROXY-013). Built only by
/// [ProxyTopology.of], so no caller can name a topology the host and the
/// router state did not produce.
sealed class ProxyTopology {
  const ProxyTopology();

  /// Whether a site running as [model] shares the proxy scope another site's
  /// activation repoints (`Contending` in the model).
  bool contends(EngineSite model) => switch (this) {
    PerSessionProxy() => false,
    ProcessGlobalProxy() => true,
    RoutedProxy(:final sharesDefaultSession) => sharesDefaultSession(model),
  };

  /// Where the [binding] puts a proxy for the whole run; under the router
  /// [sharesDefaultSession] names the sites that still share one
  /// credential.
  factory ProxyTopology.of({
    required ProxyBinding binding,
    required bool Function(EngineSite model) sharesDefaultSession,
  }) =>
      switch (binding) {
        ProxyBinding.perSite => const PerSessionProxy._(),
        ProxyBinding.routed => RoutedProxy._(sharesDefaultSession),
        ProxyBinding.processWide => const ProcessGlobalProxy._(),
      };
}

/// iOS, macOS and Linux bind a proxy per session: nothing contends.
final class PerSessionProxy extends ProxyTopology {
  const PerSessionProxy._();
}

/// Android without per-site profiles: one process-global, last-write-wins
/// override (`ProxyController`). Every loaded site contends (PROXY-008).
final class ProcessGlobalProxy extends ProxyTopology {
  const ProcessGlobalProxy._();
}

/// Android with per-site profiles (PROXY-013): the process-wide rule names
/// the loopback relay and each site presents its own credential, bought by
/// its container profile. A site with no profile runs in the default one, whose single
/// cached credential every other such site presents too, so exactly that
/// group still contends.
final class RoutedProxy extends ProxyTopology {
  const RoutedProxy._(this.sharesDefaultSession);

  final bool Function(EngineSite model) sharesDefaultSession;
}

/// What the proxy and Tor rules read: the sites by row, the site each slot
/// runs as by row, the rows of the loaded slots, the rows of the pages that
/// run as their own site (a nested screen, a wake's checks), and how the
/// host scopes a proxy.
typedef ProxySlots = ({
  List<EngineSite> sites,
  List<EngineSite> slots,
  Set<int> loaded,
  Set<int> pages,
  ProxyTopology topology,
});

/// Pure-Dart unload policy engine.
///
/// Owns the three orthogonal "should this site be unloaded?" rules:
///
///   1. Webspace switch — under legacy isolation only, sites visible only in
///      the previous webspace are unloaded so the shared cookie jar stays
///      clean. Under container isolation, sites stay resident across
///      switches.
///   2. Proxy mismatch — on Android, the WebView proxy is process-global
///      (`inapp.ProxyController` last-write-wins). Activating a site with a
///      different effective proxy would silently re-route any other loaded
///      site's next request through the new proxy, defeating the user's
///      per-site proxy choice. Force-unload conflicting sites so they can't
///      leak.
///   3. LRU cap — bound the number of concurrently loaded webviews so memory
///      stays under control. Uses [SiteRetentionPriority] to decide eviction
///      order: lowest priority (highest enum index) first, LRU within each
///      tier.
class SiteUnloadEngine {
  /// Every rule deciding which loaded sites go, and in what order, for
  /// [event]. Each rule reads the loaded set the rules before it leave.
  static ResidencyPlan plan(
    ResidencyHost host, {
    required ResidencyEvent event,
  }) {
    final models = host.models;
    // Rows hold for the plan, which awaits nothing; it names sites.
    final loaded = {for (final id in host.vars.loaded.value) _row(id, among: models)};
    final unloads = <({EngineSite site, UnloadReason reason})>[];
    void unload(Iterable<int> indices, {required UnloadReason reason}) {
      for (final i in indices.toList()) {
        if (i < 0 || i >= models.length || !loaded.remove(i)) continue;
        unloads.add((site: models[i], reason: reason));
      }
    }

    final identities = host.identities();
    // The row of the site the slot at [slot] runs as (LIR-024).
    int identityOf(int slot) => models.indexOfKey(identities[slot]);
    Set<int> proxyContenders({required int runsAs}) =>
        indicesToUnloadForProxyMismatch(
          runsAs: runsAs,
          sites: models,
          models: identities,
          loadedIndices: loaded,
          pageIndices: const {},
          topology: host.proxyTopology,
        );
    Set<int> torDissenters({required int runsAs}) => host.torAvailable
        ? indicesToUnloadForTorExitMismatch(
            runsAs: runsAs,
            sites: models,
            models: identities,
            loadedIndices: loaded,
            pageIndices: const {},
          )
        : const {};
    Map<int, SiteLifecycleState> tiers() => {
      for (final i in loaded)
        if (i >= 0 && i < models.length) i: models[i].tier.value,
    };

    switch (event) {
      case Activating(:final target):
        unload(
          [
            for (final id in conflictsOf(host, site: models[target].siteId))
              _row(id, among: models),
          ],
          reason: UnloadReason.domainConflict,
        );
        unload(
          proxyContenders(runsAs: identityOf(target)),
          reason: UnloadReason.proxyMismatch,
        );
        unload(
          torDissenters(runsAs: identityOf(target)),
          reason: UnloadReason.torExitMismatch,
        );
        final warmDrops = warmToDropForCap(
          target: models[target],
          sites: [for (final i in {...loaded, target}) models[i]],
          maxLoaded: host.caps.loaded,
        );
        unload(
          indicesToEvictForLruCap(
            targetIndex: target,
            loadedIndices: loaded,
            maxLoadedSites: host.caps.loaded,
            priorityOf: host.priorityOf,
          ),
          reason: UnloadReason.loadedSiteCap,
        );
        final cacheClears =
            SiteLifecyclePromotionEngine.pickProactiveCacheClearTargets(
              loadedIndices: loaded,
              states: tiers(),
              maxResidentSites: host.caps.resident,
              priorityOf: host.priorityOf,
            );
        return ResidencyPlan(
          unloads: unloads,
          cacheClears: [for (final i in cacheClears) models[i]],
          warmDrops: warmDrops,
        );
      case WebspaceSwitched(:final leaving):
        unload(
          indicesToUnloadOnWebspaceSwitch(
            useContainers: host.isolation is Containers,
            loadedIndices: loaded,
            leaving: leaving,
          ).where(
            (i) =>
                host.vars.isEvictable(models[i].siteId) &&
                !models[i].effectiveIncognito,
          ),
          reason: UnloadReason.webspaceSwitch,
        );
      case TorExitSettled(:final order):
        final anchor = torExitAnchor(indices: order, models: identities);
        if (anchor != null) {
          unload(
            torDissenters(runsAs: identityOf(anchor)),
            reason: UnloadReason.torExitMismatch,
          );
        }
      case NestedOpening(:final target):
        // The nested screen runs as [target] itself, whatever its slot shows,
        // so its own slot contends once that runs as another site.
        unload(
          proxyContenders(runsAs: target),
          reason: UnloadReason.proxyMismatch,
        );
        unload(
          torDissenters(runsAs: target),
          reason: UnloadReason.torExitMismatch,
        );
      case SlotIdentityChanged(:final slot):
        final contenders = proxyContenders(runsAs: identityOf(slot));
        final dissenters = torDissenters(runsAs: identityOf(slot));
        bool held(int i) => !host.vars.isEvictable(models[i].siteId);
        // A slot off screen whose route would take the site on screen, or the
        // activation's target, gives way itself instead: its webview is built
        // again under the new route when it next comes on screen (LAZY-007).
        if (!held(slot) && {...contenders, ...dissenters}.any(held)) {
          unload(
            [if (contenders.isNotEmpty) slot],
            reason: UnloadReason.proxyMismatch,
          );
          unload(
            [if (dissenters.isNotEmpty) slot],
            reason: UnloadReason.torExitMismatch,
          );
        } else {
          unload(contenders, reason: UnloadReason.proxyMismatch);
          unload(dissenters, reason: UnloadReason.torExitMismatch);
        }
    }
    return ResidencyPlan(unloads: unloads);
  }

  /// The loaded sites [site] cannot share the jar with: those on its base
  /// domain, under the legacy engine (ISO-001); under containers each site's
  /// jar is its own, so same-base-domain sites coexist (CONT-003), and an
  /// incognito site keeps nothing in the jar.
  static final conflicts = () {
    final loaded = Var<Iterable<SiteId>, SiteUnloadHost>(
      ModelVar.loaded,
      read: (w) => w.vars.loaded.value,
    );
    final containers = Constant<bool, SiteUnloadHost>(
      ModelConst.containers,
      read: (w) => w.isolation is Containers,
    ).value;
    final base = baseOf<SiteUnloadHost>();
    final incognito = incognitoOf<SiteUnloadHost>();
    const s = Bound<SiteId, SiteUnloadHost>('s');
    const t = Bound<SiteId, SiteUnloadHost>('t');
    return Def<List<SiteId>, SiteUnloadHost>(
      ModelDef.conflicts,
      params: const [s],
      body: Expr.choose(
        when: containers | incognito.has(s.it),
        then: Expr.none(),
        otherwise: loaded.value
            .minus(incognito)
            .where(
              t,
              holds: t.it.neq(s.it) & base.at(t.it).eq(base.at(s.it)),
            ),
      ),
    );
  }();

  static List<SiteId> conflictsOf(
    SiteUnloadHost host, {
    required SiteId site,
  }) => conflicts.evaluate(host, args: [site]);

  /// The row of the site [id] names in [models], -1 when none.
  static int _row(SiteId id, {required List<EngineSite> among}) =>
      among.indexWhere((m) => m.siteId == id);

  /// Runs [plan] through [unloadFlow]. A site no longer loaded when its
  /// turn comes is skipped. False when [isStale] turned true across an
  /// await, in which case the rest of the plan did not run.
  static Future<bool> apply(
    SiteUnloadHost host, {
    required ResidencyPlan plan,
    required bool Function() isStale,
  }) async {
    final flow = _start(
      host,
      plan: plan,
      isStale: isStale,
      victims: [for (final u in plan.unloads) u.site.siteId],
    );
    final left = await unloadFlow.run(
      flow,
      from: _afterUnloads(
        victims: _victims.value,
        clears: _clears.value,
      ).run(flow),
    );
    if (left == UnloadPlace.exit) return false;
    ActivationSteps.mark(ActivationStep.applied);
    return true;
  }

  static StepContext<UnloadFlow> _start(
    SiteUnloadHost host, {
    required ResidencyPlan plan,
    required bool Function() isStale,
    required List<SiteId> victims,
  }) {
    final flow = StepContext(
      UnloadFlow(host: host, plan: plan, isStale: isStale),
    );
    _victims.put(flow, value: victims);
    _clears.put(flow, value: [for (final m in plan.cacheClears) m.siteId]);
    _pickedVictims.put(flow, value: pickedOf(plan));
    return flow;
  }

  /// The sites [plan] chose, which an unload asks again about before it
  /// disposes (`fl[f].picked`).
  static List<SiteId> pickedOf(ResidencyPlan plan) => [
    for (final u in plan.unloads)
      if (u.reason.chosen) u.site.siteId,
  ];

  // ── The steps ───────────────────────────────────────────────────────────

  static const _victims = Field<List<SiteId>, UnloadFlow>(FlowField.victims);
  static const _clears = Field<List<SiteId>, UnloadFlow>(FlowField.clears);
  static const _pickedVictims = Field<List<SiteId>, UnloadFlow>(FlowField.picked);
  static const _victim = Field<SiteId, UnloadFlow>(FlowField.victim);
  static final _eachVictim = Pick(_victims.value);
  static final _eachClear = Pick(_clears.value);
  static final _loaded = Mutable<Iterable<SiteId>, UnloadFlow>.over(
    ModelVar.loaded,
    of: (w) => w.host.vars.loaded,
  );
  static final _tier = tierOf<UnloadFlow>();

  /// What the plan's maker answers and the page is told, none of it the
  /// model's: the activation's `Stale`, run by name, a victim's reason, the
  /// note of its dispose and the start of its capture, and the isolation
  /// the jar's steps are nested under.
  static final _plan = Port<PlanAnswers, UnloadFlow>(
    'plan',
    reads: const {},
    changes: const {},
    of: (w) => (
      isStale: w.isStale,
      reasonOf: w.reasonOf,
      disposed: w.disposed,
      beginNavCapture: w.host.beginNavCapture,
      isolation: w.host.isolation,
      sites: w,
    ),
  );

  /// The sites on the list (`Listed`), the page's.
  static final _listedSites = Port<List<EngineSite>, UnloadFlow>(
    'listed',
    reads: const {},
    changes: const {},
    of: (w) => w.host.models,
  );
  static final _listed = Expr.base<Iterable<SiteId>, UnloadFlow>(
    BaseOp.listed,
    args: const [],
    run: (c) => [for (final m in _listedSites.from(c)) m.siteId],
  );

  /// The runtime's variables, for the definitions over them run by name.
  static final _vars = RuntimeVars.port<SiteId, UnloadFlow>(
    reads: {ModelVar.marker, ModelVar.version},
    of: (w) => w.host.vars,
  );

  /// The plan was superseded: the plan's maker says (the activation's
  /// `Stale`; a plan outside the model, a settings save's or a tab's,
  /// carries its own).
  static final stale = ModelDef.stale.ofFlow<bool, UnloadFlow>(
    run: (c) => _plan.from(c).isStale(),
  );

  /// The plan chose the victim: a pressure plan's pick, the loaded-site
  /// cap's, or a webspace switch's (UnloadReason.chosen).
  static final picked = Def<bool, UnloadFlow>.ofFlow(
    ModelDef.picked,
    body: _pickedVictims.value.has(_victim.value),
  );
  static final _picked = picked.value;
  static final _evictable = ModelDef.evictable.over<bool, UnloadFlow>(
    [_victim.value],
    run: (c) => _vars.from(c).isEvictable(_victim.of(c)),
  );

  /// Asked again just before the dispose, with no await between them: a
  /// superseded plan's unload backs off, and so does one picked by priority
  /// whose site is no longer evictable (BUG-033). [stale] and [retry] name
  /// the disjuncts, so a mutant of the rule is one left out.
  static Def<bool, UnloadFlow> spareOf({
    required bool stale,
    required bool retry,
  }) => Def.ofFlow(
    ModelDef.spare,
    body: [
      if (stale) SiteUnloadEngine.stale,
      if (retry) _picked & ~_evictable,
    ].reduce((a, b) => a | b),
  );
  static final spare = spareOf(stale: true, retry: true);
  static final _spare = spare.value;

  /// The victim left the loaded sites while the unload waited: another plan
  /// disposed it, or a delete took it. Asked at every wait, so a site
  /// captured when it left is never captured again over a jar refilled
  /// without it (BUG-032).
  static final gone = Def<bool, UnloadFlow>.ofFlow(
    ModelDef.gone,
    body: ~_loaded.value.has(_victim.value),
  );
  static final _containers = Constant<bool, UnloadFlow>(
    ModelConst.containers,
    read: (w) => w.host.isolation is Containers,
  ).value;
  static Expr<bool, UnloadFlow> _resident(Expr<SiteId, UnloadFlow> s) =>
      _tier.at(s).eq(Expr.constant(SiteLifecycleState.resident));
  static final _dispose = disposeOf<UnloadFlow>(
    _victim,
    over: (
      loaded: _loaded,
      picked: _picked,
      current: Var<SiteId?, UnloadFlow>(
        ModelVar.current,
        read: (w) => w.host.vars.current.value,
      ).value,
      liveTarget: Expr.base(
        BaseOp.liveTarget,
        args: const [],
        run: (c) => _vars.from(c).liveTarget,
      ),
    ),
    then: (c) => _plan.from(c).disposed(_victim.of(c)),
  );
  static final _clearTier = Act.of([
    _tier.except(
      _victim.value,
      to: Expr.constant(SiteLifecycleState.cacheCleared, tla: '"cleared"'),
    ),
  ]);

  /// Where the plan goes on once a victim or a clear is spent: the next of
  /// either, else back to the activation. One rule for every table that
  /// runs the plan, each naming its own places.
  static Expr<P, W> afterUnloads<P extends Enum, W>({
    required Expr<List<SiteId>, W> victims,
    required Expr<List<SiteId>, W> clears,
    required P next,
    required P nextClear,
    required P applied,
  }) => Expr.choose(
    when: ~victims.isEmpty,
    then: to(next),
    otherwise: Expr.choose(
      when: ~clears.isEmpty,
      then: to(nextClear),
      otherwise: to(applied),
    ),
  );

  static Expr<UnloadPlace, UnloadFlow> _afterUnloads({
    required Expr<List<SiteId>, UnloadFlow> victims,
    required Expr<List<SiteId>, UnloadFlow> clears,
  }) => afterUnloads(
    victims: victims,
    clears: clears,
    next: UnloadPlace.next,
    nextClear: UnloadPlace.nextClear,
    applied: UnloadPlace.applied,
  );

  /// The jar's places are the jar engine's table, run in the jar's turn
  /// over a view of this flow (ISO-002).
  static Future<UnloadPlace> _inJar(
    StepView<UnloadFlow> c, {
    required UnloadPlace from,
  }) => switch (_plan.from(c).isolation) {
    SharedJar(:final jar) => jar.unloadInTurn(
      StepContext.sharing(
        c,
        world: UnloadWorld(
          engine: jar,
          vars: _vars.from(c),
          sites: _plan.from(c).sites,
          answers: (
            spared: () => _spare.run(c),
            disposed: () => _plan.from(c).disposed(_victim.of(c)),
            picked: () => _picked.run(c),
            gone: () => gone.value.run(c),
          ),
        ),
      ),
      from: from,
    ),
    Containers() => throw StateError(
      'a flow at ${from.name} under containers: the jar\'s places are '
      'reached only by the jar path out of uNav',
    ),
  };

  /// The plan's unloads, then its cache clears.
  /// The victim's back stack captured before it goes, when its reason
  /// keeps one.
  static final _capture = captureSteps<SiteId, UnloadFlow, UnloadPlace>(
    names: (
      read: ActivationStep.unloadNavReply,
      save: ActivationStep.unloadNavSave,
    ),
    places: (save: UnloadPlace.uNavSave, after: to(UnloadPlace.uCaptured)),
    unsave: (
      name: ActivationStep.unloadNavUnsave,
      place: UnloadPlace.uNavUnsave,
    ),
    of: (
      site: _victim.value,
      built: (w, {required site}) => w.siteOf(site).tabBinding.built,
      hosts: (w, {required site}) => w.siteOf(site).tabHostIds,
      listed: _listed,
      persists: (w, {required site}) => w.siteOf(site).persistsNavState,
      begin: (c) {
        final plan = _plan.from(c);
        final site = plan.sites.siteOf(_victim.of(c));
        final reason = plan.reasonOf(site.siteId);
        LogService.instance.log(
          LogTag.siteUnload,
          message: 'Unloading site "${site.name}": ${reason.label}',
          level: reason.logLevel,
          sensitivity: LogSensitivity.sensitive,
        );
        return _keeps.run(c) ? plan.beginNavCapture(site.siteId) : null;
      },
      marks: _victim.value,
      keeps: _keeps,
    ),
  );

  /// Whether the victim's reason keeps its back stack (PAUSE-007): a home
  /// reset's does not, which the model knows by its flow's kind.
  static final _keeps = () {
    final notReset = const Field<FlowKind, UnloadFlow>(FlowField.kind).value
        .neq(Expr.constant(FlowKind.unload));
    return Expr.handPaired<bool, UnloadFlow>(
      HandPaired.unloadKeeps,
      tla: notReset.tla,
      run: (c) {
        final keeps = _plan.from(c).reasonOf(_victim.of(c)).keepsNavState;
        assert(
          !const Field<FlowKind, UnloadFlow>(FlowField.kind).isSet(c) ||
              keeps == notReset.run(c),
          'a home reset, and no other unload, keeps no back stack',
        );
        return keeps;
      },
      reads: notReset.reads,
    );
  }();

  static final unloadFlow = StepTable<UnloadFlow, UnloadPlace>(
    UnloadPlace.values,
    awaited: {UnloadPlace.afterUnload},
    vars: [_loaded],
    at: (place) => switch (place) {
      // The next site of the plan, unloaded if still loaded.
      UnloadPlace.next => Step(
        ActivationStep.nextUnload,
        holds: null,
        pick: _eachVictim,
        site: _eachVictim.it,
        branches: [
          Branch(
            StepOutcome.skip,
            when: ~_loaded.value.has(_eachVictim.it),
            then: [_victims.becomes(_victims.value.without(_eachVictim.it))],
            next: _afterUnloads(
              victims: _victims.value.without(_eachVictim.it),
              clears: _clears.value,
            ),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.unload,
          then: [
            _victims.becomes(_victims.value.without(_eachVictim.it)),
            _victim.becomes(_eachVictim.it),
          ],
          next: to(UnloadPlace.uNav),
        ),
      ),
      // The victim's back stack captured, in the capture's steps.
      UnloadPlace.uNav => _capture.read,
      UnloadPlace.uNavSave => _capture.save,
      UnloadPlace.uNavUnsave => _capture.unsave!,
      // The container path disposes here, the jar path waits for the jar's
      // turn.
      UnloadPlace.uCaptured => Step(
        ActivationStep.unloadCaptured,
        holds: null,
        site: _victim.value,
        branches: [
          Branch(
            StepOutcome.gone,
            when: gone.value,
            then: unloadReturn(_victim, disposed: false),
            next: to(UnloadPlace.afterUnload),
          ),
          Branch(
            StepOutcome.spared,
            when: _spare,
            then: [backoff(), ...unloadReturn(_victim, disposed: false)],
            next: to(UnloadPlace.afterUnload),
          ),
          Branch(
            StepOutcome.disposed,
            when: _containers,
            then: [
              _dispose,
              evictedMid(),
              ...unloadReturn(_victim, disposed: true),
            ],
            next: to(UnloadPlace.afterUnload),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.queued,
          then: [
            Lock.jar.enqueue(),
          ],
          next: to(UnloadPlace.uTurn),
        ),
      ),
      UnloadPlace.uTurn ||
      UnloadPlace.uCap ||
      UnloadPlace.uSave ||
      UnloadPlace.uKept => const Within(_inJar),
      // isStale between unloads.
      UnloadPlace.afterUnload => Step(
        ActivationStep.afterUnload,
        holds: null,
        branches: [
          Branch(
            StepOutcome.stale,
            when: stale,
            then: [],
            next: to(UnloadPlace.exit),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.go,
          then: [],
          next: _afterUnloads(victims: _victims.value, clears: _clears.value),
        ),
      ),
      // The plan's next cache clear, run if the site is still a loaded
      // resident.
      UnloadPlace.nextClear => Step(
        ActivationStep.nextClear,
        holds: null,
        pick: _eachClear,
        site: _eachClear.it,
        branches: [
          Branch(
            StepOutcome.clear,
            when: _loaded.value.has(_eachClear.it) & _resident(_eachClear.it),
            then: [
              _clears.becomes(_clears.value.without(_eachClear.it)),
              _victim.becomes(_eachClear.it),
            ],
            next: to(UnloadPlace.cc),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.skip,
          then: [_clears.becomes(_clears.value.without(_eachClear.it))],
          next: _afterUnloads(
            victims: _victims.value,
            clears: _clears.value.without(_eachClear.it),
          ),
        ),
      ),
      // clearWebViewCache returns: the site moves to "cleared" if it is
      // still a loaded resident; a concurrent path may have promoted or
      // unloaded it meanwhile.
      UnloadPlace.cc => Step(
        ActivationStep.cacheReply,
        holds: null,
        call: Call(
          run: (c) {
            final site = _plan.from(c).sites.siteOf(_victim.of(c));
            LogTag.siteUnload.debug(
              'Clearing the cache of site "${site.name}"',
              sensitive: true,
            );
            return site.clearWebViewCache();
          },
          writes: const [],
        ),
        site: _victim.value,
        branches: [
          Branch(
            StepOutcome.stale,
            when: stale,
            then: [_victim.cleared(none: 0)],
            next: to(UnloadPlace.exit),
          ),
          Branch(
            StepOutcome.cleared,
            when: _loaded.value.has(_victim.value) & _resident(_victim.value),
            then: [_clearTier, _victim.cleared(none: 0)],
            next: _afterUnloads(victims: _victims.value, clears: _clears.value),
          ),
        ],
        otherwise: Otherwise(
          StepOutcome.kept,
          then: [_victim.cleared(none: 0)],
          next: _afterUnloads(victims: _victims.value, clears: _clears.value),
        ),
      ),
      UnloadPlace.applied || UnloadPlace.exit => const Leaves(),
    },
  );

  /// The loaded sites a webspace switch leaves behind: none under
  /// containers, where each keeps its own jar; on the shared jar, those it
  /// stops showing.
  static Set<int> indicesToUnloadOnWebspaceSwitch({
    required bool useContainers,
    required Set<int> loadedIndices,
    required Set<int> leaving,
  }) => useContainers ? const <int>{} : loadedIndices.intersection(leaving);

  /// The running sites whose proxy a webview running as [runsAs] would
  /// repoint: a slot as the site its active tab runs as, a nested screen or
  /// a wake's check as its own site.
  static List<SiteId> proxyContendersOf(
    ResidencyHost host, {
    required SiteId runsAs,
  }) => [
    for (final i in indicesToUnloadForProxyMismatch(
      runsAs: _row(runsAs, among: host.models),
      sites: host.models,
      models: host.identities(),
      loadedIndices: _rows(host, of: host.vars.loaded.value),
      pageIndices: _rows(host, of: host.vars.pages),
      topology: host.proxyTopology,
    ))
      host.models[i].siteId,
  ];

  /// The running sites whose Tor exit a webview running as [runsAs] would
  /// repoint.
  static List<SiteId> torDissentersOf(
    ResidencyHost host, {
    required SiteId runsAs,
  }) => [
    for (final i in indicesToUnloadForTorExitMismatch(
      runsAs: _row(runsAs, among: host.models),
      sites: host.models,
      models: host.identities(),
      loadedIndices: _rows(host, of: host.vars.loaded.value),
      pageIndices: _rows(host, of: host.vars.pages),
    ))
      host.models[i].siteId,
  ];

  static Set<int> _rows(SiteUnloadHost host, {required Iterable<SiteId> of}) => {
    for (final id in of) _row(id, among: host.models),
  };

  /// Sites that must be unloaded because a webview running as the site at
  /// row [runsAs] would repoint a proxy they share out from under them:
  /// every mismatched sibling that contends for it under [topology], so at
  /// most one proxy is ever in force for a contending group. [models] is
  /// what each of the [sites]' slots runs as; [pageIndices] are the rows of
  /// the pages that run as their own site.
  static Set<int> indicesToUnloadForProxyMismatch({
    required int runsAs,
    required List<EngineSite> sites,
    required SlotIdentities models,
    required Set<int> loadedIndices,
    required Set<int> pageIndices,
    required ProxyTopology topology,
  }) => _overSlots(
    proxyContenders,
    runsAs: runsAs,
    slots: (
      sites: sites,
      slots: models,
      loaded: loadedIndices,
      pages: pageIndices,
      topology: topology,
    ),
  );

  /// The running webviews that share the proxy scope the site [a] contends
  /// for and run another route: a webview running as [a] would repoint
  /// their proxy (PROXY-008). A loaded slot is read as the site it runs as
  /// (LIR-024), a page as its own site; one running as [a] already has its
  /// route, so a slot needs no exception for itself. With the site id, two
  /// Tor sites differ by their isolation tags, so one rule never carries
  /// both and puts them on one circuit (TOR-003).
  static final proxyContenders = () {
    const a = Bound<int, ProxySlots>('a');
    const t = Bound<int, ProxySlots>('t');
    Expr<bool, ProxySlots> differs(Expr<int, ProxySlots> as) =>
        _contending.has(as) & _route.at(as).neq(_route.at(a.it));
    return Def<List<int>, ProxySlots>(
      ModelDef.proxyContenders,
      params: const [a],
      body: Expr.choose(
        when: ~_contending.has(a.it),
        then: Expr.none(),
        otherwise: _slotsLoaded
            .where(t, holds: differs(_runsAs(t.it)))
            .union(_pagesRunning.where(t, holds: differs(t.it))),
      ),
    );
  }();

  /// The running webviews whose Tor exit constraint differs from [a]'s,
  /// when [a] routes through Tor: a webview running as [a] repoints the one
  /// `ExitNodes`. Slots and pages are read as [proxyContenders] reads them.
  static final torDissenters = () {
    const a = Bound<int, ProxySlots>('a');
    const t = Bound<int, ProxySlots>('t');
    Expr<bool, ProxySlots> differs(Expr<int, ProxySlots> as) =>
        _exit.at(as).neq(_noExit) & _exit.at(as).neq(_exit.at(a.it));
    return Def<List<int>, ProxySlots>(
      ModelDef.torDissenters,
      params: const [a],
      body: Expr.choose(
        when: _exit.at(a.it).eq(_noExit),
        then: Expr.none(),
        otherwise: _slotsLoaded
            .where(t, holds: differs(_runsAs(t.it)))
            .union(_pagesRunning.where(t, holds: differs(t.it))),
      ),
    );
  }();

  /// The row of the site [slot] runs as (`RunsAs`, the tabs' definition).
  static Expr<int, ProxySlots> _runsAs(Expr<int, ProxySlots> slot) =>
      ModelDef.runsAs.over([slot], run: (c) => _rowOf(_world.from(c), slot: slot.run(c)));

  static int _rowOf(ProxySlots w, {required int slot}) {
    final row = w.sites.indexOfKey(w.slots[slot]);
    assert(row >= 0, 'slot $slot runs as a site that is not listed');
    return row;
  }

  static final _world = Port<ProxySlots, ProxySlots>(
    'world',
    reads: const {},
    changes: const {},
    of: (w) => w,
  );

  /// The loaded slots, by row (`loaded`).
  static final _slotsLoaded = Var<Iterable<int>, ProxySlots>(
    ModelVar.loaded,
    read: (w) => w.loaded,
  ).value;

  /// The pages whose traffic runs, by row, each as its own site: a nested
  /// screen and a wake's checks (the model's `Pages`).
  static final _pages = Port<Iterable<int>, ProxySlots>(
    'pages',
    reads: const {},
    changes: const {},
    of: (w) => w.pages,
  );
  static final _pagesRunning = ModelDef.pages.named<Iterable<int>, ProxySlots>(
    run: _pages.from,
  );

  /// The sites that share a contended proxy scope (`Contending`): every
  /// site under a process-global proxy, those in the default session under
  /// the router, none per session.
  static final _contending = Members<int, ProxySlots>(
    ModelConst.contending,
    test: (w, {required member}) => w.topology.contends(w.sites[member]),
  );

  /// The route a site's traffic takes (`Route`): its effective settings.
  static final _route = Indexed<int, ProxyRouteKey, ProxySlots>.fixed(
    ModelConst.route,
    read: (w, {required at}) => ProxyConflictEngine.routeOf(
      w.sites[at].proxySettings,
      siteId: w.sites[at].siteId,
    ),
  );

  /// A site's Tor exit constraint (`TorExit`), `0` when it does not route
  /// through Tor.
  static final _exit = Indexed<int, String?, ProxySlots>.fixed(
    ModelConst.torExit,
    read: (w, {required at}) => _torExitPin(w.sites[at]),
  );
  static final _noExit = Expr.constant<String?, ProxySlots>(null, tla: '0');

  /// [rule] for a webview running as the site at row [runsAs] over
  /// [slots], skipping rows no slot has.
  static Set<int> _overSlots(
    Def<List<int>, ProxySlots> rule, {
    required int runsAs,
    required ProxySlots slots,
  }) {
    final n = slots.slots.length;
    if (runsAs < 0 || runsAs >= n) return const <int>{};
    assert(slots.sites.length == n, 'a slot for each site');
    Set<int> rows(Iterable<int> of) => {for (final i in of) if (i >= 0 && i < n) i};
    final world = (
      sites: slots.sites,
      slots: slots.slots,
      loaded: rows(slots.loaded),
      pages: rows(slots.pages),
      topology: slots.topology,
    );
    return rule
        .call([Expr.constant<int, ProxySlots>(runsAs)])
        .run(StepContext(world))
        .toSet();
  }

  /// Sites that must be unloaded because a webview running as the site at
  /// row [runsAs] would repoint the process-global Tor `ExitNodes` out from
  /// under them.
  ///
  /// Same shape as [indicesToUnloadForProxyMismatch] and for the same
  /// reason: `ExitNodes`/`StrictNodes` are global client options in
  /// `tor(1)` — unlike the isolation flags they cannot be scoped to a
  /// `SocksPort`, so one tor cannot serve two countries at once, and iOS
  /// forbids a second process to run a second tor in. Two loaded sites
  /// pinned to different countries would therefore share whichever pin was
  /// written last, which is precisely the silent mis-routing the
  /// fail-closed posture exists to prevent (TOR-014).
  ///
  /// Any difference conflicts, *including* unpinned against pinned. An
  /// unpinned Tor site is not indifferent: leaving it loaded beside a `{de}`
  /// site would route it through Germany too, because there is only one
  /// `ExitNodes` — a country the user never chose for it, silently, on
  /// account of an unrelated site. "No pin" therefore reads as "must be
  /// unrestricted" and is a constraint like any other.
  ///
  /// Sites that do not route through Tor at all are untouched: `ExitNodes`
  /// says nothing about where their traffic goes.
  static Set<int> indicesToUnloadForTorExitMismatch({
    required int runsAs,
    required List<EngineSite> sites,
    required SlotIdentities models,
    required Set<int> loadedIndices,
    required Set<int> pageIndices,
  }) => _overSlots(
    torDissenters,
    runsAs: runsAs,
    slots: (
      sites: sites,
      slots: models,
      loaded: loadedIndices,
      pages: pageIndices,
      topology: const PerSessionProxy._(),
    ),
  );

  /// The `ExitNodes` value that should be in force while [indices] are the
  /// loaded sites, or null when nothing among them wants a pinned exit.
  ///
  /// Well-defined only because [indicesToUnloadForTorExitMismatch] has
  /// already evicted every site that disagrees: the loaded Tor sites share
  /// one constraint by construction, so the first one found answers for all
  /// of them. Pass the site being activated first, since it is the one
  /// whose constraint the eviction was computed against.
  ///
  /// Derived from the loaded set rather than from a single site so that
  /// clearing a pin in settings, or unloading the site that held it, drops
  /// the pin instead of leaving it applied to whatever loads next.
  static String? torExitNodesFor({
    required Iterable<int> indices,
    required SlotIdentities models,
  }) {
    for (final i in indices) {
      if (i < 0 || i >= models.length) continue;
      if (_torExitPin(models[i]) == null) continue;
      return torExitNodesOf(models[i]);
    }
    return null;
  }

  /// The `ExitNodes` value [site]'s own settings ask for: null when it pins
  /// no country or does not route through Tor.
  static String? torExitNodesOf(EngineSite site) =>
      switch (_torExitPin(site)) {
        _torUnpinned => null,
        final pin => pin,
      };

  /// The site whose exit constraint wins among [indices], in their order:
  /// the first that routes through Tor. Null when none does.
  ///
  /// [torExitNodesFor] reads the pin off the same site, so evicting what
  /// [indicesToUnloadForTorExitMismatch] names against it leaves every
  /// loaded Tor site agreeing with the pin that goes into force.
  static int? torExitAnchor({
    required Iterable<int> indices,
    required SlotIdentities models,
  }) {
    for (final i in indices) {
      if (i < 0 || i >= models.length) continue;
      if (_torExitPin(models[i]) != null) return i;
    }
    return null;
  }

  /// Whether the Tor sites among [indices] are all archive-tier.
  ///
  /// Such a pin may use a GeoIP table already on the device but must not
  /// download one (ARCH-006): the file would be a trace outside the
  /// archive's keyspace, and with no app-tier site pinned, its presence
  /// would say an archived site was. False when no Tor site is among them.
  static bool torExitPinIsArchiveOnly({
    required Iterable<int> indices,
    required SlotIdentities models,
  }) {
    var any = false;
    for (final i in indices) {
      if (i < 0 || i >= models.length) continue;
      if (_torExitPin(models[i]) == null) continue;
      if (!models[i].isArchiveTier) return false;
      any = true;
    }
    return any;
  }

  /// Stands in for a Tor site that pins no country. Distinct from null,
  /// which means the site does not use Tor and so is indifferent to
  /// `ExitNodes` entirely. Not a legal `ExitNodes` value, so it cannot
  /// collide with a real pin.
  static const String _torUnpinned = '<unpinned>';

  /// The site's effective exit-country constraint, or null when it has
  /// none because it does not route through Tor.
  ///
  /// Read off the *effective* settings, so a site on DEFAULT inherits the
  /// global proxy's country, and a country left over on a site since
  /// switched to SOCKS5 constrains nothing.
  static String? torExitConstraint(EngineSite model) => _torExitPin(model);

  /// The sites a Tor sync reads, in the order that decides the pin: the
  /// site on screen while it is loaded, then the loaded ones, most recently
  /// used first. A site on screen but not loaded waits for its activation,
  /// whose plan moves the exit (LIR-024).
  static Set<S> torSyncOrder<S extends EngineSite>({
    required S? shown,
    required Iterable<S> loaded,
  }) => {
    if (shown != null && loaded.hasKey(shown)) shown,
    ...loaded.toList().reversed,
  };

  static String? _torExitPin(EngineSite model) {
    final effective = resolveEffectiveProxy(
      model.proxySettings,
      siteId: model.siteId,
    );
    if (effective.type != ProxyType.TOR) return null;
    return effective.exitNodesValue ?? _torUnpinned;
  }

  /// The warm views the loaded-site cap lets go of before any site: as many
  /// as [sites]' views, each site's own and its warm ones, exceed
  /// [maxLoaded], at most every one (TAB-024). Those of sites other than
  /// [target] first, then [target]'s, hosted before own in each, least
  /// recently used first within each.
  static List<WarmUnit> warmToDropForCap({
    required EngineSite target,
    required List<EngineSite> sites,
    required int maxLoaded,
  }) {
    final units = [
      for (final s in sites)
        for (final t in s.warmViews.keys) (s, t),
    ];
    final over = sites.length + units.length - maxLoaded;
    if (over <= 0) return const [];
    return inDropOrder(units, onScreen: target).take(over).toList();
  }

  /// [units] in the order warm views go (TAB-024): those of sites other
  /// than [onScreen] first, then its own, hosted before own in each, least
  /// recently used first within each.
  static List<WarmUnit> inDropOrder(
    Iterable<WarmUnit> units, {
    required EngineSite? onScreen,
  }) {
    int rank(WarmUnit u) {
      final (site, tab) = u;
      final hosted = site.tabs.any((t) => t.id == tab && t.hostSiteId != null);
      return (identical(site, onScreen) ? 2 : 0) + (hosted ? 0 : 1);
    }
    DateTime used(WarmUnit u) =>
        u.$1.tabs.firstWhere((t) => t.id == u.$2).lastActiveAt;
    return [...units]..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : used(a).compareTo(used(b));
    });
  }

  /// LRU eviction set. Returns the indices to evict (oldest first) so that
  /// [loadedIndices] plus [targetIndex] fits within [maxLoadedSites].
  static List<int> indicesToEvictForLruCap({
    required int targetIndex,
    required Set<int> loadedIndices,
    required int maxLoadedSites,
    required SiteRetentionResolver priorityOf,
  }) {
    final projected = loadedIndices.contains(targetIndex)
        ? loadedIndices.length
        : loadedIndices.length + 1;
    final overflow = projected - maxLoadedSites;
    if (overflow <= 0) return const [];
    return evictionOrder(
      loadedIndices.where((i) => i != targetIndex),
      priorityOf: priorityOf,
    ).take(overflow).toList();
  }
}

/// What an unload's steps ask of the plan's maker and tell the page
/// ([SiteUnloadEngine]'s `plan` port).
typedef PlanAnswers = ({
  bool Function() isStale,
  UnloadReason Function(SiteId site) reasonOf,
  void Function(SiteId site) disposed,
  NavCapture? Function(SiteId site) beginNavCapture,
  Isolation isolation,
  SitesById sites,
});

/// What the unload engine's flow runs against: the plan, its page, and
/// whether the activation that made it was superseded.
final class UnloadFlow implements Capturing, SitesById {
  UnloadFlow({required this.host, required this.plan, required this.isStale});

  final SiteUnloadHost host;
  final ResidencyPlan plan;
  final bool Function() isStale;

  @override
  NavCapture? capture;

  /// A site of the plan, the very one it names, else the host's.
  @override
  EngineSite siteOf(SiteId id) {
    for (final u in plan.unloads) {
      if (u.site.siteId == id) return u.site;
    }
    for (final m in plan.cacheClears) {
      if (m.siteId == id) return m;
    }
    return host.siteOf(id);
  }

  UnloadReason reasonOf(SiteId site) =>
      plan.unloads.firstWhere((u) => u.site.siteId == site).reason;

  void disposed(SiteId site) =>
      host.noteUnloaded(site, reason: reasonOf(site));
}

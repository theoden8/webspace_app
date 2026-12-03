import 'dart:async';

import 'package:meta/meta.dart' show visibleForTesting;

import 'package:webspace/controllers/page_host.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/site_set_commit.dart';
import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/cookie_isolation.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/runtime_vars.dart';
import 'package:webspace/services/site_lifecycle_promotion_engine.dart';
import 'package:webspace/services/step_flow.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/tab_leaves.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';

/// What an import asks of the page beside its steps.
abstract interface class SiteImportHost implements PageHost {
  /// The next frame, which unmounts the webviews of sites no longer loaded.
  Future<void> endOfFrame();

  /// [drop] in the parts the import's steps run it in, so the lists move in
  /// the landing's turn (`SiteSetCommit.stage`).
  SiteSetStage stageSites(SiteDrop drop);
}

/// Where an import waits.
enum ImportPlace {
  importSites,
  iTurn,
  iSnap,
  iSave,
  iNuke,
  iSetHeld,
  iLandTurn,
  iLand,
  iFrame,
  done,
}

/// A settings import's restore of the sites (BACKUP-003): a site the
/// backup carries again, by id, stays on the list with its container and
/// its own session, the backup's cookies seed only the sites it brings
/// new, and every listed site it does not carry stays (BACKUP-017). On the
/// shared jar the import first waits for the jar's turn, saves the share of
/// each loaded site and empties the jar, sets back the share each loaded
/// incognito site holds in memory, and lands in that turn (ISO-015), those
/// sites still loaded (INC-007).
final class SiteImport {
  SiteImport(this._sites, {required SiteImportHost host}) : _host = host;

  final SiteRuntime _sites;
  final SiteImportHost _host;

  /// Puts [replacement]'s sites in the lists; false, changing nothing,
  /// while another import runs.
  Future<bool> replace(SitesReplaced replacement) async {
    final c = StepContext(ImportFlow._(this, replacement: replacement));
    if (!importTable.admits(ImportPlace.importSites, on: c)) return false;
    final next = importTable.runInput(c, from: ImportPlace.importSites);
    _running = true;
    try {
      await importTable.run(c, from: next);
    } finally {
      _running = false;
    }
    return true;
  }

  /// Whether an import is under way: the model's `"import" \in Kinds`.
  bool _running = false;

  /// The tables an import runs from, printed into the model: its own
  /// steps, and those it takes in the jar's turn.
  static StepTable<ImportFlow, ImportPlace> get importTable => _importTable;
  static StepTable<ImportFlow, ImportPlace> get turnTable => _turnTable;

  /// The jar's turn taken with only the carried sites' shares to save, the
  /// mutant `importmergedrops`: a loaded site the backup does not carry
  /// stays listed and loses its session to the jar's empty.
  @visibleForTesting
  static List<Effect<ImportFlow>> get carriedOnlyShares => [
    Lock.jar.takeTurn(),
    _ls.becomes(_carriedOnly.inOrder),
  ];
}

/// What an import's steps run against: on the shared jar, the jar's turn
/// too.
final class ImportFlow extends JarWorld implements SiteModels {
  ImportFlow._(this.controller, {required this.replacement});

  final SiteImport controller;
  final SitesReplaced replacement;

  SiteRuntime get _sites => controller._sites;

  @override
  CookieIsolationEngine get engine => switch (_sites.isolation) {
    SharedJar(:final jar) => jar,
    Containers() => throw StateError('an import on containers takes no turn'),
  };

  @override
  RuntimeVars<SiteId> get vars => _sites.vars;

  @override
  SiteModels get sites => this;

  /// A listed or held site, else one the import replaced.
  @override
  WebViewModel siteOf(SiteId id) =>
      _sites.find(id) ?? _replaced.firstWhere((m) => m.siteId == id);

  /// The page's commit of the replacement.
  late final SiteSetStage _stage = controller._host.stageSites(replacement);

  /// The sites listed as the import landed, which it replaced or kept.
  List<WebViewModel> _replaced = const [];

  Future<void> prepare() => _stage.prepare();

  /// A site carried again keeps the session it has, which on the shared
  /// jar its share just saved, not the backup's, and the tabs it has
  /// (BACKUP-003); then the lists move.
  void land({required Commit commit}) {
    _replaced = List.of(_sites.models);
    final containers = _sites.isolation is Containers;
    for (final m in replacement.sites) {
      final row = _replaced.indexOfKey(m);
      // The backup's cookies reach a container only through its webview's
      // first controller: a site it brings new, and a carried one whose
      // restore the user chose (BACKUP-003).
      if (containers &&
          m.cookies.isNotEmpty &&
          (row < 0 || replacement.restoreCookiesForSiteIds.contains(m.siteId))) {
        m.pendingContainerCookies.queue(m.cookies);
      }
      if (row >= 0) {
        final listed = _replaced[row];
        final current = listed.cookies;
        m.cookies = replacement.restoreCookiesForSiteIds.contains(m.siteId)
            ? [
                ...current.where((cookie) => cookie.isSecure == true),
                ...m.cookies,
              ]
            : List.of(current);
        WebViewModel.tabsCell.write(at: m, to: listed.tabs, commit: commit);
        WebViewModel.activeTabCell
            .write(at: m, to: listed.activeTabId, commit: commit);
      }
    }
    _stage.land(commit: commit);
  }

  /// What follows the commit, then the frame that unmounts the webviews of
  /// sites no longer loaded.
  Future<void> frame() async {
    await _stage.follow();
    await controller._host.endOfFrame();
  }
}

/// The page's commit, which merges the backup into the lists, empties the
/// loaded set but for the incognito sites it spares on the shared jar and
/// the screen, and lets go of every other listed webview
/// (`SiteRuntime.apply`); the frame that unmounts them.
final _landPort = Port<ImportLanding, ImportFlow>(
  'land',
  reads: const {},
  changes: {
    ModelVar.gone,
    ModelVar.loaded,
    ModelVar.current,
    ModelVar.version,
    ModelVar.tier,
    ModelVar.signedIn,
    ModelVar.built,
    ModelVar.hist,
    ModelVar.warm,
    ModelVar.held,
    ModelVar.epoch,
    ModelVar.rows,
  },
  of: (w) => (prepare: w.prepare, land: w.land),
);

/// The import's commit as its landing steps reach it ([_landPort]).
typedef ImportLanding = ({
  Future<void> Function() prepare,
  void Function({required Commit commit}) land,
});
final _framePort = Port<Future<void> Function(), ImportFlow>(
  'frame',
  reads: {ModelVar.current, ModelVar.version, ModelVar.page},
  changes: {ModelVar.views},
  of: (w) => w.frame,
);

/// The sites listed as the import landed.
final _page = Port<List<WebViewModel>, ImportFlow>(
  'page',
  reads: {ModelVar.gone},
  changes: const {},
  of: (w) => w._replaced,
);

/// Whether an import runs.
final _runs = Port<bool Function(), ImportFlow>(
  'runs',
  reads: {ModelVar.fl},
  changes: const {},
  of: (w) => () => w.controller._running,
);

/// The jar's turn as the import takes it.
final _turn = Port<({CookieIsolationEngine jar, ImportFlow world}), ImportFlow>(
  'turn',
  reads: const {},
  changes: const {},
  of: (w) => (jar: w.engine, world: w),
);

final _importKind = Field<FlowKind, ImportFlow>(FlowField.kind);
final _ls = Field<List<SiteId>, ImportFlow>(FlowField.ls);

final _containers = Constant<bool, ImportFlow>(
  ModelConst.containers,
  read: (w) => w._sites.useContainers,
).value;

/// The sites the backup carries, the model's `Importing`.
final _importing = Constant<Iterable<SiteId>, ImportFlow>(
  ModelConst.importing,
  read: (w) => [for (final m in w.replacement.sites) m.siteId],
).value;

/// Whether the world imports a backup: the code may import one any time,
/// an empty one too.
final _imports = Expr.ofConstant<bool, ImportFlow>(
  ModelConst.imports,
  run: (_) => true,
);

final _listed = Expr.base<Iterable<SiteId>, ImportFlow>(
  BaseOp.listed,
  args: const [],
  run: (c) => [for (final m in _page.from(c)) m.siteId],
);
final _running = Expr.inFlight<ImportFlow>(
  FlowKind.import,
  run: (c) => _runs.from(c)(),
);

final _importLoaded = Mutable<Iterable<SiteId>, ImportFlow>.over(
  ModelVar.loaded,
  of: (w) => w._sites.vars.loaded,
);
final _importCurrent = Mutable<SiteId?, ImportFlow>.over(
  ModelVar.current,
  of: (w) => w._sites.vars.current,
);
final _importVersion = Mutable<int, ImportFlow>.over(
  ModelVar.version,
  of: (w) => w._sites.vars.version,
);
final _importGone = Mutable<Iterable<SiteId>, ImportFlow>.remote(
  ModelVar.gone,
);
final _importViews = Mutable<Iterable<SiteId>, ImportFlow>.remote(
  ModelVar.views,
);
final _signedIn = Mutable<Iterable<SiteId>, ImportFlow>.remote(
  ModelVar.signedIn,
);

/// `rows`, which the land writes as it merges the code's list.
final _importRows = Mutable<Iterable<SiteId>, ImportFlow>.remote(
  ModelVar.rows,
);
final _noSite = Expr.constant<SiteId?, ImportFlow>(null, tla: '0');

final _done = GoTo<ImportFlow, ImportPlace>(to(ImportPlace.done));

/// The frame unmounts every webview whose site is not loaded, every listed
/// one among them.
final _frame = Await<ImportFlow, ImportPlace>(
  ActivationStep.importFrameReply,
  at: ImportPlace.iFrame,
  holds: null,
  call: Call.on(
    _framePort,
    run: (c) => c.api(),
    writes: [
      _importViews.becomes(
        _importViews.value.less(_importViews.value.less(_importLoaded.value)),
      ),
    ],
  ),
  decide: Ends(StepOutcome.none, next: _done),
);

/// The landing: the backup's sites join the list or take the place of the
/// listed ones they share an id with, every other listed site stays
/// (BACKUP-017), the loaded set and the screen empty but for the spared
/// incognito sites, every other listed webview goes, a carried site is a
/// new model at the first tier, and the version moves. The sites it brings back follow the listed ones, as the code's
/// list appends them (`ImportedRows`). A site it brings onto the list
/// starts signed out: whatever session it had left with it, and the
/// backup's cookies are all it has (BACKUP-003).
List<Write<ImportFlow>> _landWrites() => [
  _importGone.becomes(_importGone.value.less(_importing)),
  _importRows.becomes(
    Expr.base(
      BaseOp.importedRows,
      args: const [],
      run: (_) => throw StateError(
        'the rows an import leaves are the land\'s to make',
      ),
    ),
  ),
  _signedIn.becomes(_signedIn.value.less(_importing.less(_listed))),
  _importLoaded.becomes(_spared),
  _importCurrent.becomes(_noSite),
  _importVersion.becomes(_importVersion.value.plus(1)),
  tierOf<ImportFlow>().exceptEach(
    _importing,
    x: Bound('s'),
    to: Expr.constant(SiteLifecycleState.resident, tla: '"resident"'),
  ),
  ...webViewsGone(_listed.less(_spared.less(_importing))),
];

/// The loaded incognito sites an import keeps loaded on the shared jar, as
/// a switch does (INC-007): their sessions live only in the jar and in
/// memory, and the import set them back after emptying it. A carried one
/// is a new model whose webview the next frame builds.
final _spared = Expr.choose(
  when: _containers,
  then: Expr.none<SiteId, ImportFlow>(),
  otherwise: _importLoaded.value.cap([incognitoOf<ImportFlow>()]),
);

Call<ImportFlow> _landCall() => Call.on(
  _landPort,
  run: (c) => c.api.prepare(),
  then: (c) => _landPort.from(c).land(commit: c.commit),
  writes: _landWrites(),
);

/// On containers the import lands at once.
final _land = Await<ImportFlow, ImportPlace>(
  ActivationStep.importLandReply,
  at: ImportPlace.iLand,
  holds: null,
  call: _landCall(),
  decide: Ends(StepOutcome.none, next: _frame),
);

final _importFlow = FlowInput<ImportFlow, ImportPlace>(
  ActivationStep.importSites,
  at: ImportPlace.importSites,
  enabled: _imports & ~_running,
  decide: When(
    _containers,
    then: Ends(
      StepOutcome.go,
      does: [_importKind.becomes(Expr.constant(FlowKind.import))],
      next: _land,
    ),
    otherwise: Ends(
      StepOutcome.queued,
      does: [
        _importKind.becomes(Expr.constant(FlowKind.import)),
        Lock.jar.enqueue(),
      ],
      next: GoTo(to(ImportPlace.iTurn)),
    ),
  ),
);

final _importSteps = _importFlow.steps;

/// The steps from the jar's turn to the landing, in that turn.
Future<ImportPlace> _inTurn(
  StepView<ImportFlow> c, {
  required ImportPlace from,
}) {
  final (:jar, :world) = _turn.from(c);
  final flow = StepContext.sharing(c, world: world);
  return jar.inTurn(flow, run: () => _turnTable.run(flow, from: from));
}

final StepTable<ImportFlow, ImportPlace> _importTable = StepTable(
  ImportPlace.values,
  ending: {ImportPlace.done},
  vars: [_importLoaded, _importCurrent, _importVersion],
  at: (place) => switch (place) {
    ImportPlace.importSites ||
    ImportPlace.iLand ||
    ImportPlace.iFrame => _importSteps[place]!,
    ImportPlace.iTurn ||
    ImportPlace.iSnap ||
    ImportPlace.iSave ||
    ImportPlace.iNuke ||
    ImportPlace.iSetHeld ||
    ImportPlace.iLandTurn => const Within(_inTurn),
    ImportPlace.done => const Leaves(),
  },
);

/// The shares an import that saved only the carried sites' would save: a
/// listed site it does not carry stays and loses its session to the nuke.
final _carriedOnly = () {
  final l = Bound<SiteId, ImportFlow>('l');
  return _importLoaded.value.where(l, holds: _importing.has(l.it));
}();

/// A refusal of the jar: what it held stays unsaved, and the import goes
/// on to empty it and land (ISO-014).
Refused<ImportFlow, ImportPlace> _refused({required ImportPlace next}) =>
    Refused(
      refusal: CookieIsolationEngine.jarRefusal,
      when: Expr.ofConstant(ModelConst.jarRefuses, run: (_) => true),
      then: [_ls.becomes(Expr.none())],
      next: to(next),
    );

final _shares = CookieIsolationEngine.shareSteps<ImportFlow, ImportPlace>(
  marks: (
    snap: ActivationStep.importSnapReply,
    save: ActivationStep.importSaveReply,
  ),
  save: ImportPlace.iSave,
  nuke: ImportPlace.iNuke,
  urlsOf: (c) => _ls.of(c),
  stale: null,
  refused: _refused(next: ImportPlace.iNuke),
);

final StepTable<ImportFlow, ImportPlace> _turnTable = StepTable(
  ImportPlace.values,
  vars: [_importLoaded, _importCurrent, _importVersion],
  at: (place) => switch (place) {
    ImportPlace.iTurn => Step(
      ActivationStep.grantImport,
      holds: null,
      granted: Lock.jar,
      otherwise: Otherwise(
        StepOutcome.snap,
        then: [Lock.jar.takeTurn(), _ls.becomes(_importLoaded.value.inOrder)],
        next: to(ImportPlace.iSnap),
      ),
    ),
    ImportPlace.iSnap => _shares.snap,
    ImportPlace.iSave => _shares.save,
    ImportPlace.iNuke => CookieIsolationEngine.nukeStep(
      ActivationStep.importNukeReply,
      next: ImportPlace.iLandTurn,
      held: ImportPlace.iSetHeld,
      refused: _refused(next: ImportPlace.iLandTurn),
    ),
    ImportPlace.iSetHeld => CookieIsolationEngine.setHeldStep(
      ActivationStep.importSetHeldReply,
      at: ImportPlace.iSetHeld,
      next: ImportPlace.iLandTurn,
    ),
    ImportPlace.iLandTurn => Step(
      ActivationStep.importLandTurnReply,
      holds: CookieIsolationEngine.holdsTurn(),
      call: _landCall(),
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _ls.becomes(Expr.none()),
          _snapNone,
          _todoNone,
          Lock.jar.release(),
        ],
        next: to(ImportPlace.iFrame),
      ),
    ),
    ImportPlace.importSites ||
    ImportPlace.iLand ||
    ImportPlace.iFrame ||
    ImportPlace.done => const Leaves(),
  },
);

final _snapNone = Field<List<Cookie>, ImportFlow>(
  FlowField.snap,
).becomes(Expr.none());
final _todoNone = Field<List<SiteId>, ImportFlow>(
  FlowField.todo,
).becomes(Expr.none());

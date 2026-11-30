import 'dart:typed_data';

import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/tab_leaves.dart';

/// A capture of a site's back stack, keyed by the tab its webview was built
/// for as the capture began (TAB-003): [read] waits on the webview, then
/// [stillHolds] says whether that tab is still listed under the same key,
/// and [save] writes its file, answering whether the store took it. A close
/// or a reroute may land in either await, so a save that lands after its
/// tab left the key takes the file back ([unsave]); a flow has a step at
/// each ([captureSteps]).
abstract interface class NavCapture {
  Future<Uint8List?> read();
  bool stillHolds();
  Future<bool> save(Uint8List bytes);
  Future<void> unsave();
}

/// A flow's world, which holds the capture in flight between its steps.
abstract interface class Capturing {
  abstract NavCapture? capture;
}

/// What a capture needs of its flow: the [site], how its webview's tab is
/// read ([built]) and the site each of its tabs was opened to run as
/// ([hosts]), the sites listed ([listed]) and whether a site keeps back
/// stacks at all ([persists]), how the
/// capture [begin]s, what the steps mark ([marks], the site unless the
/// flow marks nothing), and, for a flow that keeps the back stack it reads
/// only sometimes, when it does ([keeps]): [begin] reads it and begins no
/// capture where it does not hold.
typedef CaptureOf<S, W> = ({
  Expr<S, W> site,
  TabId? Function(W world, {required S site}) built,
  Map<TabId, S> Function(W world, {required S site}) hosts,
  Expr<Iterable<S>, W> listed,
  bool Function(W world, {required S site}) persists,
  NavCapture? Function(StepView<W> c) begin,
  Expr<Object?, W>? marks,
  Expr<bool, W>? keeps,
});

/// The steps' names, as `ActivationStep` has them.
typedef CaptureNames = ({ActivationStep read, ActivationStep save});

/// Where the save waits, and where the steps go on to.
typedef CapturePlaces<P, W> = ({P save, Expr<P, W> after});

/// The step that takes a saved file back, and where it waits.
typedef CaptureUnsave<P> = ({ActivationStep name, P place});

/// The steps of a capture of a site's back stack in a flow over [W]
/// (TAB-003): the read waits on the webview, keyed by the tab read as the
/// capture began (`Call.reads`), and goes on without a write (`skip`) when
/// the site keeps no back stack or that tab closed or moved meanwhile; the
/// save waits on the file write, and when that tab closed or moved while it
/// was out (`gone`), the [unsave] waits on the file's removal, so no file
/// outlives the key it was written under (BUG-036). A flow with none keeps
/// every other tab handler out while it captures (`Inv_OneTabFlow`), so its
/// tab cannot move and the save asserts it still holds. The read's own
/// [first] branches come before the drop. The model decides the drop for the sites
/// it follows (`Tabbed`) and writes no file for the others; the code follows
/// every site.
({Step<W, P> read, Step<W, P> save, Step<W, P>? unsave})
captureSteps<S extends Object, W extends Capturing, P extends Enum>({
  required CaptureNames names,
  required CapturePlaces<P, W> places,
  required CaptureOf<S, W> of,
  required CaptureUnsave<P>? unsave,
  List<Branch<W, P>> first = const [],
}) {
  final tab = capTab<W>();
  final bytes = capHist<W>();
  final keyedAs = capAs<S, W>();
  // The capture in flight, code-only state of the flow, whose save writes
  // the tab's file.
  final inFlight = Port<Capturing, W>(
    'capture',
    reads: const {},
    changes: {ModelVar.file},
    of: (w) => w,
  );
  final noBytes = Expr.constant<Uint8List?, W>(null, tla: '0');
  // The tab is still listed, and still runs as the site whose key the
  // capture began under: a reroute between them moved it to another key.
  // Both read off the site's tabs and their hosts ([CaptureOf.hosts]).
  final listed = Indexed<S, Iterable<TabId>, W>.reported(
    ModelVar.tabs,
    read: (w, {required at}) => of.hosts(w, site: at).keys,
  );
  final hosts = hostReported<S, W>(read: of.hosts);
  final holds =
      listed.at(of.site).has(tab.value) &
      keyedAs.value.eq(hosts.at(of.site).at(tab.value.unwrapped));
  // The capture reads nothing where it began with no key to write under
  // (its webview had no tab, or that tab's host was off the list), where
  // that tab is no longer the site's (a tab's id is never listed again once
  // it closed, so one gone as the capture began is gone at its reply), or
  // under a site that keeps no back stack (LIR-022), all as the model
  // follows the site's tabs; where the site keeps none; or where the flow
  // keeps none: `beginNavCapture` begins none there, and the code's is
  // asserted to be the model's.
  final noNavState = Members<S, W>(
    ModelConst.noNavState,
    test: (w, {required member}) => !of.persists(w, site: member),
  );
  final tabGone = ~listed.at(of.site).has(tab.value);
  final readsNothing =
      tabbedOf<S, W>().has(of.site) &
          (keyedAs.value.eq(Expr.constant<S?, W>(null, tla: '0')) |
              tabGone |
              noNavState.has(keyedAs.value.unwrapped)) |
      noNavState.has(of.site);
  final kept = of.keeps;
  final rule = kept == null ? readsNothing : readsNothing | ~kept;
  final none = Expr.chosen<bool, W>(
    among: rule,
    run: (c) {
      final none = inFlight.from(c).capture == null || tabGone.run(c);
      assert(none == rule.run(c), 'a capture begins where the model reads');
      return none;
    },
  );
  return (
    read: Step(
      names.read,
      holds: null,
      call: bytes.receives(
        run: (c) async {
          final capture = inFlight.from(c).capture = of.begin(c);
          return capture?.read();
        },
        reply: bytes.value,
        reads: captureStart<S, W>(
          of.site,
          built: of.built,
          hosts: of.hosts,
          listed: of.listed,
        ),
      ),
      site: of.marks,
      branches: [
        ...first,
        Branch(
          StepOutcome.skip,
          when: none |
              tabbedOf<S, W>().has(of.site) & (bytes.value.eq(noBytes) | ~holds),
          then: [],
          next: places.after,
        ),
      ],
      otherwise: Otherwise(StepOutcome.go, then: [], next: to(places.save)),
    ),
    save: Step(
      names.save,
      holds: null,
      call: Call.on(
        inFlight,
        run: (c) => c.api.capture!.save(bytes.of(c)!),
        writes: [captured<S, W>(of.site)],
      ),
      site: of.marks,
      branches: [
        if (unsave != null)
          Branch(
            StepOutcome.gone,
            when: tabbedOf<S, W>().has(of.site) & ~holds,
            then: [],
            next: to(unsave.place),
          ),
      ],
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          if (unsave == null)
            Note((c) {
              assert(
                holds.run(c),
                'a tab moved while the capture keyed by it saved (TAB-003)',
              );
            }, reads: holds.reads),
        ],
        next: places.after,
      ),
    ),
    unsave: switch (unsave) {
      (:final name, place: _) => Step(
        name,
        holds: null,
        call: Call.on(
          inFlight,
          run: (c) => c.api.capture!.unsave(),
          writes: [uncaptured<S, W>(of.site)],
        ),
        site: of.marks,
        otherwise: Otherwise(StepOutcome.none, then: [], next: places.after),
      ),
      null => null,
    },
  );
}

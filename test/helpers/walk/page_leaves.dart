import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/model_names.dart';
import 'package:webspace/services/step_table.dart';

/// Where the page's going is: no flow's place, since its step moves none.
enum PagePlace { leave }

/// The page as Flutter keeps it: mounted until it is unmounted, which every
/// host's `mounted` reads.
final class PageMount {
  bool up = true;
}

/// What the page's going runs against: the page, and whether the world
/// lets it go at all (`PageGoes`).
final class PageWorld {
  PageWorld(this.mount, {required this.goes});

  final PageMount mount;
  final bool goes;
}

/// The page going away (`PageGone`): Flutter unmounts the page's State, so
/// its `mounted` reads false from then on. No step of the app takes it, so
/// this table is the fake platform's and the walk runs it. After it no tab
/// input lands, and a tab flow in flight ends at its next gone arm.
abstract final class PageLeaves {
  /// Unmounts [mount], in a world that lets the page go ([goes]).
  static void leave(PageMount mount, {required bool goes}) {
    final c = StepContext(PageWorld(mount, goes: goes));
    if (table.admits(PagePlace.leave, on: c)) {
      table.runEnvironment(c, at: PagePlace.leave);
    }
  }

  static final StepTable<PageWorld, PagePlace> table = StepTable(
    PagePlace.values,
    vars: [_page],
    at: (place) => switch (place) {
      PagePlace.leave => Step.environment(
        ActivationStep.pageGone,
        enabled: _goes & _page.value,
        otherwise: Otherwise(
          StepOutcome.none,
          then: [
            Act.of([_page.becomes(Expr.constant(false))]),
          ],
          next: to(PagePlace.leave),
        ),
      ),
    },
  );
}

final _goes = Constant<bool, PageWorld>(
  ModelConst.pageGoes,
  read: (w) => w.goes,
).value;

final _page = Mutable<bool, PageWorld>(
  ModelVar.page,
  read: (w) => w.mount.up,
  write: (w, {required to}) => w.mount.up = to,
);

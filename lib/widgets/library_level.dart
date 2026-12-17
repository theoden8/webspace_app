import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/library_layout.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/launcher_grid.dart';

/// A level's items [at] of the way [from] one placement [to] another.
final class LibraryPlacing {
  const LibraryPlacing({required this.from, required this.to, required this.at});

  const LibraryPlacing.settled(LibraryPlacement placement)
    : from = placement,
      to = placement,
      at = 1;

  final LibraryPlacement from;
  final LibraryPlacement to;
  final double at;

  /// How far the items have turned into rows.
  double get list => lerpDouble(_rows(from), _rows(to), at)!;

  /// Whether the items are on their way, their places moving with the layout
  /// rather than sliding after it.
  bool get moving => at > 0 && at < 1 && from != to;

  static double _rows(LibraryPlacement placement) => switch (placement.form) {
    LibraryForm.rows => 1,
    LibraryForm.icons => 0,
  };
}

/// The padding around a level's items laid out one way, and the gaps between
/// them across and down.
typedef LevelSpacing = ({EdgeInsets padding, double across, double down});

/// One level of the library as it lays out (WEBSPACE-015): how tall its rows
/// are, how tall its icons are in a column so wide, the narrowest column an
/// icon keeps its whole caption in, the share of its height Automatic fills
/// ([LibraryStyle.packedFillOf]), and how each is spaced.
final class LibraryLevel {
  const LibraryLevel({
    required this.rowExtent,
    required this.iconExtent,
    required this.iconColumnMin,
    required this.fill,
    required this.icons,
    required this.rows,
  });

  final double rowExtent;
  final double Function(double column) iconExtent;
  final double iconColumnMin;
  final double fill;
  final LevelSpacing icons;
  final LevelSpacing rows;

  LevelSpacing _of(LibraryForm form) => switch (form) {
    LibraryForm.rows => rows,
    LibraryForm.icons => icons,
  };

  double _column(
    LibraryForm form, {
    required int columns,
    required double width,
  }) {
    final spacing = _of(form);
    return (width -
            spacing.padding.horizontal -
            spacing.across * (columns - 1)) /
        columns;
  }

  /// How many columns at least [min] wide fit [width].
  int _fitting(LibraryForm form, {required double min, required double width}) {
    final spacing = _of(form);
    return ((width - spacing.padding.horizontal + spacing.across) /
            (min + spacing.across))
        .floor()
        .clamp(1, LibraryStyle.maxColumns);
  }

  double _extent(LibraryPlacement placement, {required double width}) =>
      switch (placement.form) {
        LibraryForm.rows => rowExtent,
        LibraryForm.icons => iconExtent(
          _column(LibraryForm.icons, columns: placement.columns, width: width),
        ),
      };

  /// What the level has room for, [width] wide and [height] tall.
  LibraryRoom room({required double width, required double height}) {
    final gridColumns = _fitting(
      LibraryForm.icons,
      min: iconColumnMin,
      width: width,
    );
    final rowColumns = _fitting(
      LibraryForm.rows,
      min: LibraryStyle.packedRowMinWidth,
      width: width,
    );
    int tall(LibraryForm form, {required double extent}) {
      final spacing = _of(form);
      return math.max(
        0,
        ((height * fill - spacing.padding.vertical + spacing.down) /
                (extent + spacing.down))
            .floor(),
      );
    }

    return (
      gridColumns: gridColumns,
      rowColumns: rowColumns,
      mostColumns: [
        gridColumns,
        rowColumns,
        LibraryStyle.packedColumns,
      ].reduce(math.max),
      rowsTall: tall(LibraryForm.rows, extent: rowExtent),
      iconsTall: (columns) => tall(
        LibraryForm.icons,
        extent: iconExtent(
          _column(LibraryForm.icons, columns: columns, width: width),
        ),
      ),
    );
  }

  /// Each item's place [placing] has it at, across [width].
  LauncherMorph morph(LibraryPlacing placing, {required double width}) =>
      LauncherMorph(
        from: _delegate(placing.from, width: width),
        to: _delegate(placing.to, width: width),
        at: placing.at,
      );

  SliverGridDelegateWithFixedCrossAxisCount _delegate(
    LibraryPlacement placement, {
    required double width,
  }) {
    final spacing = _of(placement.form);
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: placement.columns,
      crossAxisSpacing: spacing.across,
      mainAxisSpacing: spacing.down,
      mainAxisExtent: _extent(placement, width: width),
    );
  }

  /// How wide a column of [placement] is across [width].
  double column(LibraryPlacement placement, {required double width}) =>
      _column(placement.form, columns: placement.columns, width: width);

  /// One line of [placement] as its own grid, [extent] tall, and the gap
  /// before the line after it: a level whose lines are each as tall as their
  /// own items need lays out one of these per line (WEBSPACE-022).
  ({SliverGridDelegateWithFixedCrossAxisCount grid, double down}) line(
    LibraryPlacement placement, {
    required double extent,
  }) {
    final spacing = _of(placement.form);
    return (
      grid: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: placement.columns,
        crossAxisSpacing: spacing.across,
        mainAxisExtent: extent,
      ),
      down: spacing.down,
    );
  }

  /// The padding around the items, [placing] of the way.
  EdgeInsets padding(LibraryPlacing placing) => EdgeInsets.lerp(
    _of(placing.from.form).padding,
    _of(placing.to.form).padding,
    placing.at,
  )!;

  /// How tall [count] items are as [placement] has them, padding and all.
  double height(
    LibraryPlacement placement, {
    required int count,
    required double width,
  }) {
    final spacing = _of(placement.form);
    final lines = (count / placement.columns).ceil();
    return spacing.padding.vertical +
        lines * _extent(placement, width: width) +
        math.max(0, lines - 1) * spacing.down;
  }
}

/// How one level of the library lays out its items, following its [pref]
/// (WEBSPACE-015) among the layouts it [offers], a stored one it does not
/// offer read as Automatic, and the switch from the layout it had to the one
/// it has, which moves rather than jumps unless motion is reduced ([still]).
final class LibraryLayoutMotion {
  LibraryLayoutMotion({
    required this.pref,
    required TickerProvider vsync,
    required this.still,
    this.offers = _every,
  }) : assert(offers(LibraryLayout.auto), 'every level offers Automatic'),
       _from = _read(pref, offers: offers),
       _to = _read(pref, offers: offers),
       _switch = AnimationController(
         vsync: vsync,
         duration: Motion.layoutMorph,
         value: 1,
       ) {
    animation = CurvedAnimation(parent: _switch, curve: Motion.layoutCurve);
    pref.listenable.addListener(_changed);
  }

  final AppPref<String> pref;
  final bool Function() still;
  final bool Function(LibraryLayout layout) offers;
  final AnimationController _switch;
  late final CurvedAnimation animation;
  LibraryLayout _from;
  LibraryLayout _to;

  LibraryLayout get mode => _to;

  /// Where [count] items in [room] stand on the way from where the layout
  /// this level had puts them to where the one it has does.
  LibraryPlacing placing({required int count, required LibraryRoom room}) => LibraryPlacing(
    from: _from.place(count: count, room: room),
    to: _to.place(count: count, room: room),
    at: animation.value,
  );

  /// The layouts the switch offers, in its order.
  List<LibraryLayout> get offered => [
    for (final layout in LibraryLayout.values)
      if (offers(layout)) layout,
  ];

  /// Where the switch's thumb is, in segments from the first.
  double get thumb {
    final order = offered;
    return lerpDouble(
      order.indexOf(_from),
      order.indexOf(_to),
      animation.value,
    )!;
  }

  static bool _every(LibraryLayout layout) => true;

  static LibraryLayout _read(
    AppPref<String> pref, {
    required bool Function(LibraryLayout layout) offers,
  }) {
    final stored = LibraryLayout.of(pref.value);
    return offers(stored) ? stored : LibraryLayout.auto;
  }

  void choose(LibraryLayout layout) {
    assert(offers(layout), 'a level is set only to a layout it offers');
    unawaited(pref.set(layout.name));
  }

  void _changed() {
    final next = _read(pref, offers: offers);
    if (next == _to) return;
    _from = _to;
    _to = next;
    if (still()) {
      _switch.value = 1;
    } else {
      unawaited(_switch.forward(from: 0));
    }
  }

  void dispose() {
    pref.listenable.removeListener(_changed);
    animation.dispose();
    _switch.dispose();
  }
}

/// A switch between a level of the library's layouts, set app-wide by its
/// [layout]'s pref; its thumb slides as the level turns.
class LibraryLayoutSwitch extends StatelessWidget {
  const LibraryLayoutSwitch({super.key, required this.layout});

  final LibraryLayoutMotion layout;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final loc = AppLocalizations.of(context);
    const segment = LibraryStyle.layoutSwitchSegment;
    return AnimatedBuilder(
      animation: Listenable.merge([layout.animation, layout.pref.listenable]),
      builder: (context, _) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Center(
          widthFactor: 1,
          child: Container(
            padding: const EdgeInsets.all(LibraryStyle.layoutSwitchInset),
            decoration: ShapeDecoration(
              color: LibraryStyle.field(theme.brightness),
              shape: const StadiumBorder(),
            ),
            child: Stack(
              children: [
                PositionedDirectional(
                  start: segment.width * layout.thumb,
                  top: 0,
                  width: segment.width,
                  height: segment.height,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.accentIndicator,
                      shape: const StadiumBorder(),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final option in layout.offered)
                      _segment(
                        theme,
                        option: option,
                        label: switch (option) {
                          LibraryLayout.auto => loc.libraryAutoView,
                          LibraryLayout.grid => loc.libraryGridView,
                          LibraryLayout.list => loc.libraryListView,
                        },
                        icon: switch (option) {
                          LibraryLayout.auto =>
                            Icons.auto_awesome_mosaic_outlined,
                          LibraryLayout.grid => Icons.grid_view_rounded,
                          LibraryLayout.list => Icons.view_agenda_outlined,
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _segment(
    ThemeData theme, {
    required LibraryLayout option,
    required String label,
    required IconData icon,
  }) {
    final at = layout.offered.indexOf(option);
    final on = (1 - (layout.thumb - at).abs()).clamp(0.0, 1.0);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: layout.mode == option,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => layout.choose(option),
          child: SizedBox.fromSize(
            size: LibraryStyle.layoutSwitchSegment,
            child: Icon(
              icon,
              size: IconSizes.inline,
              color: Color.lerp(
                theme.colorScheme.onSurfaceVariant,
                theme.colorScheme.onPrimary,
                on,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

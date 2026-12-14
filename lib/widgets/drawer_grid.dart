import 'package:flutter/material.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';

/// How the legacy drawer lays out what it lists, its sites or its
/// webspaces: one column of wide rows while they fit its height, else the
/// fewest columns of tiles, each an icon over its name, they fit in, up to
/// four, past which they scroll.
class DrawerGrid {
  const DrawerGrid._({required this.columns, required this.extent});

  /// The grid's [count] entries in a drawer [height] tall.
  factory DrawerGrid.of(
    BuildContext context, {
    required int count,
    required double height,
  }) {
    // 48 for the icon and padding, 40 for the name under it, which grow with
    // the system text size (A11Y-006).
    final extent = 48 + MediaQuery.textScalerOf(context).scale(40);
    final most = count < 1 ? 1 : count;
    final rows = ((height - padding.vertical + gap) / (extent + gap))
        .floor()
        .clamp(1, most);
    return DrawerGrid._(
      columns: most > rows ? (most / rows).ceil().clamp(1, 4) : 1,
      extent: extent,
    );
  }

  static const padding = EdgeInsets.only(left: 8, right: 8, bottom: 8, top: 4);

  /// The space between two rows, and between two columns.
  static const gap = 4.0;

  final int columns;
  final double extent;

  SliverGridDelegate get delegate => SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisSpacing: gap,
    crossAxisSpacing: gap,
    mainAxisExtent: extent,
  );

  /// Whether an entry laid out in [size] is a row, its icon at the start,
  /// rather than a tile.
  static bool isWide(Size size) => size.width > size.height * 1.5;

  /// The tint and outline of the entry the drawer has selected.
  static BoxDecoration selected(ThemeData theme) => BoxDecoration(
    borderRadius: BorderRadius.circular(Radii.xl),
    color: theme.colorScheme.primaryContainer.withAlpha(80),
    border: Border.all(
      color: theme.colorScheme.accentIndicator,
      width: LibraryStyle.selectionWidth,
    ),
  );

  /// The padding inside a row, or inside a tile.
  static EdgeInsets inset({required bool wide}) => wide
      ? const EdgeInsets.symmetric(vertical: 4, horizontal: 12)
      : const EdgeInsets.symmetric(vertical: 6, horizontal: 2);
}

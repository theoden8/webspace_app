import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';

/// How the legacy drawer lays out what it lists, its sites or its
/// webspaces: one column of wide rows while they fit its height, else the
/// fewest columns of tiles, each an icon over its name, they fit in, up to
/// four, past which they scroll.
/// What a drawer grid lists, which decides how tall a row packed beside
/// others is.
enum DrawerEntry {
  /// A site keeps a tile's height in a row: its grants wrap under its name.
  site,

  /// A webspace's row is its glyph beside its name and count, no taller.
  webspace,
}

class DrawerGrid {
  const DrawerGrid._({
    required this.columns,
    required this.extent,
    required this.edges,
  });

  /// The grid's [count] [entry]s in a drawer [width] wide and [height] tall,
  /// laid out within [edges].
  /// Entries packed into columns wide enough for a row are rows as tall as
  /// one, so the grid keeps no room a tile would need (WEBSPACE-021).
  factory DrawerGrid.of(
    BuildContext context, {
    required int count,
    required double width,
    required double height,
    required DrawerEntry entry,
    EdgeInsets edges = padding,
  }) {
    final scale = MediaQuery.textScalerOf(context);
    // 48 for the icon and padding, 40 for the name under it, which grow with
    // the system text size (A11Y-006).
    final tile = 48 + scale.scale(40);
    final tiles = _columns(count: count, height: height, extent: tile);
    if (tiles == 1) return DrawerGrid._(columns: 1, extent: tile, edges: edges);
    final double row = switch (entry) {
      DrawerEntry.site => tile,
      // 8 for the row's inset, then a glyph 36 tall or its two lines.
      DrawerEntry.webspace => 8 + math.max(36.0, scale.scale(32)),
    };
    final across = _columns(
      count: count,
      height: height,
      extent: row,
    ).clamp(2, 4).toInt();
    final cell = (width - edges.horizontal - gap * (across - 1)) / across;
    if (cell >= LibraryStyle.packedRowMinWidth && isWide(Size(cell, row))) {
      return DrawerGrid._(columns: across, extent: row, edges: edges);
    }
    return DrawerGrid._(columns: tiles, extent: tile, edges: edges);
  }

  /// The fewest columns, up to four, in which [count] entries [extent] tall
  /// fit [height].
  static int _columns({
    required int count,
    required double height,
    required double extent,
  }) {
    final most = count < 1 ? 1 : count;
    final rows = ((height - padding.vertical + gap) / (extent + gap))
        .floor()
        .clamp(1, most);
    return most > rows ? (most / rows).ceil().clamp(1, 4).toInt() : 1;
  }

  static const padding = EdgeInsets.only(left: 8, right: 8, bottom: 8, top: 4);

  /// The space between two rows, and between two columns.
  static const gap = 4.0;

  final int columns;
  final double extent;

  /// The space around the grid, inside the [width] it was given.
  final EdgeInsets edges;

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

  /// An entry that is a button with no picture of its own (a webspace),
  /// filled as the List's cards are.
  static BoxDecoration card(ThemeData theme) => BoxDecoration(
    borderRadius: BorderRadius.circular(Radii.xl),
    color: theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow,
  );

  /// The padding inside a row, or inside a tile.
  static EdgeInsets inset({required bool wide}) => wide
      ? const EdgeInsets.symmetric(vertical: 4, horizontal: 12)
      : const EdgeInsets.symmetric(vertical: 6, horizontal: 2);
}

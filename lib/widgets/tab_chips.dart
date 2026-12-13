import 'package:flutter/material.dart';

import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/site_address.dart';

/// What a tab chip asks of the page: open a tab, close one, add one. Every
/// one goes through the tabs controller, as the Tabs sheet's do.
typedef TabChipActions = ({
  void Function(WebViewModel site, {required TabId tabId}) open,
  void Function(WebViewModel site, {required TabId tabId}) close,
  void Function(WebViewModel site) add,
});

/// A drag of a tab chip onto another site (LIR-025): the sites the tab may
/// move to, and the move, as the Tabs sheet's "Move to site..." makes it.
typedef TabChipMove = ({
  List<WebViewModel> Function(WebViewModel site, {required TabId tabId}) sites,
  void Function(WebViewModel site,
      {required TabId tabId, required WebViewModel into}) run,
});

/// A tab chip a long press lifted: the site it is in, and its tab.
typedef DraggedTabChip = ({WebViewModel site, TabId tabId});

/// A site's tabs as a row of chips, in the order they were opened, then a +
/// that adds one: the site strip's tabs, or stacked one to a line, the
/// sidebar squares'. Neither can nest, so a tab opened from another carries a
/// mark.
class TabChips extends StatelessWidget {
  const TabChips({
    super.key,
    required this.site,
    required this.isCurrent,
    required this.actions,
    this.stacked = false,
    this.move,
  });

  final WebViewModel site;

  /// Whether [site] is on screen, so its active tab is the page.
  final bool isCurrent;
  final TabChipActions actions;

  /// One chip to a line, each as wide as the column (the squares' panel).
  final bool stacked;

  /// Where a long press lifts a chip that may move to another site; null
  /// where no site takes a drop.
  final TabChipMove? move;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    Widget chip(TabRow row, {required bool fill, required bool closes}) =>
        TabChip(
          label: row.tab.title?.isNotEmpty == true
              ? row.tab.title!
              : addressOf(row.tab.url, loc: loc),
          active: isCurrent && row.tab.id == site.activeTabId,
          openedFrom: row.depth > 0,
          fill: fill,
          onOpen: () => actions.open(site, tabId: row.tab.id),
          onClose: !closes || site.tabs.length < 2
              ? null
              : () => actions.close(site, tabId: row.tab.id),
        );
    Widget lifted(TabRow row) {
      final drawn = chip(row, fill: stacked, closes: true);
      final moves = move;
      if (moves == null || moves.sites(site, tabId: row.tab.id).isEmpty) {
        return drawn;
      }
      return LongPressDraggable<DraggedTabChip>(
        data: (site: site, tabId: row.tab.id),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: Material(
          type: MaterialType.transparency,
          child: chip(row, fill: false, closes: false),
        ),
        childWhenDragging:
            Opacity(opacity: TabRows.draggingOpacity, child: drawn),
        child: drawn,
      );
    }
    final chips = <Widget>[
      for (final row in TabLifecycleEngine.treeOrder(site.tabs)) lifted(row),
      IconButton(
        iconSize: IconSizes.action,
        tooltip: loc.tabsNewTab,
        icon: const Icon(Icons.add),
        onPressed: () => actions.add(site),
      ),
    ];
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...chips.take(chips.length - 1),
          Align(alignment: AlignmentDirectional.centerStart, child: chips.last),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final chip in chips)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: chip,
          ),
      ],
    );
  }
}

/// One tab in [TabChips].
class TabChip extends StatelessWidget {
  const TabChip({
    super.key,
    required this.label,
    required this.active,
    required this.openedFrom,
    this.fill = false,
    required this.onOpen,
    required this.onClose,
  });

  /// The mark of a tab opened from another, found by tests.
  static const Key openedFromMark = ValueKey('tab-chip-opened-from');

  final String label;
  final bool active;
  final bool openedFrom;

  /// As wide as it is given, its label taking the room, and drawn nearly as
  /// tall as its tap target, so chips stacked a line each sit close.
  final bool fill;
  final VoidCallback onOpen;

  /// Null for a site's only tab, which nothing replaces.
  final VoidCallback? onClose;

  /// How tall the chip is drawn, centred in its taller tap target.
  static const double _drawn = 32;
  static const double _drawnFilled = 40;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final loc = AppLocalizations.of(context);
    final shape = _Inset(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.md),
        side: BorderSide(
          color: active ? scheme.accentIndicator : scheme.outlineVariant,
          width: active ? 1.5 : Chrome.hairlineWidth,
        ),
      ),
      by: (TapTargets.compact - (fill ? _drawnFilled : _drawn)) / 2,
    );
    return Semantics(
      container: true,
      button: true,
      selected: active,
      child: Material(
        color: active ? scheme.secondaryContainer : scheme.surface,
        shape: shape,
        child: InkWell(
          onTap: onOpen,
          customBorder: shape,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxWidth: fill ? double.infinity : 180,
                minHeight: TapTargets.compact),
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                  start: Spacing.sm, end: onClose == null ? Spacing.sm : 0),
              child: Row(
                mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  if (openedFrom) ...[
                    Container(
                      key: openedFromMark,
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: scheme.onSurfaceVariant,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: Spacing.xs),
                  ],
                  Flexible(
                    fit: fill ? FlexFit.tight : FlexFit.loose,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: active ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  if (onClose case final close?)
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints.tightFor(width: 28, height: 28),
                      iconSize: IconSizes.inline,
                      tooltip: loc.tabsCloseTab,
                      icon: const Icon(Icons.close),
                      onPressed: close,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [shape] drawn [by] in from the top and bottom of the box it is given, so a
/// chip and its ink stay their drawn height inside a taller tap target.
class _Inset extends ShapeBorder {
  const _Inset(this.shape, {required this.by});

  final ShapeBorder shape;
  final double by;

  Rect _drawn(Rect rect) =>
      Rect.fromLTRB(rect.left, rect.top + by, rect.right, rect.bottom - by);

  @override
  EdgeInsetsGeometry get dimensions => shape.dimensions;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      shape.getInnerPath(_drawn(rect), textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      shape.getOuterPath(_drawn(rect), textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
      shape.paint(canvas, _drawn(rect), textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => _Inset(shape.scale(t), by: by * t);

  // Material animates a shape it is handed anew unless it is equal.
  @override
  bool operator ==(Object other) =>
      other is _Inset && other.shape == shape && other.by == by;

  @override
  int get hashCode => Object.hash(shape, by);
}

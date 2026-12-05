import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/settings/navigation_choices.dart';
import 'package:webspace/settings/setting_labels.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/sidebar_rail.dart';

/// What the open sidebar shows, and the toggle in its title row that
/// switches it (TAB-034).
typedef SidebarView = ({
  SidebarStyle style,
  ValueChanged<SidebarStyle> onChanged,
});

/// The open sidebar: a title row with its view toggle and its collapse
/// button at the top right (the sidebar icon, not a cross), then what it
/// shows, the tab tree or the squares; a grip on its right edge resizes it.
/// What heads the sidebar.
sealed class SidebarHeading {
  const SidebarHeading(this.child);

  final Widget child;
}

/// One line beside the buttons: the webspace's name.
final class SidebarTitle extends SidebarHeading {
  const SidebarTitle(super.child);
}

/// Taller, centred across the sidebar under the buttons' corner: the legacy
/// drawer's header.
final class SidebarBanner extends SidebarHeading {
  const SidebarBanner(super.child);
}

class SiteSidebar extends StatelessWidget {
  const SiteSidebar({
    super.key,
    required this.width,
    required this.heading,
    required this.body,
    this.view,
    required this.onCollapse,
    required this.collapseTooltip,
    this.footer,
    this.onResize,
    this.onResizeEnd,
  });

  final double width;

  final SidebarHeading heading;
  final Widget body;

  /// The squares or the tab tree; null shows no toggle.
  final SidebarView? view;
  final VoidCallback onCollapse;

  /// The rail on a docked sidebar; putting it away on the drawer and the
  /// full-screen sidebar.
  final String collapseTooltip;

  /// Under what it shows: the legacy design's Add Site.
  final Widget? footer;

  /// The grip's drag, by how far it moved; null shows no grip.
  final ValueChanged<double>? onResize;
  final VoidCallback? onResizeEnd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final hairline = Chrome.hairline(isDark: isDark);
    final buttons = [
      if (view case (:final style, :final onChanged))
        IconButton(
          tooltip: _other(style).label(AppLocalizations.of(context)),
          icon: Icon(switch (_other(style)) {
            SidebarStyle.squares => Icons.grid_view,
            SidebarStyle.tree => Icons.account_tree_outlined,
          }),
          onPressed: () => onChanged(_other(style)),
        ),
      IconButton(
        tooltip: collapseTooltip,
        color: theme.colorScheme.primary,
        icon: const SidebarIcon(),
        onPressed: onCollapse,
      ),
    ];
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: Chrome.bar(isDark: isDark),
        border: BorderDirectional(
          end: BorderSide(color: hairline, width: Chrome.hairlineWidth),
        ),
      ),
      // Over the app bar it reaches the status bar, which its colour fills.
      child: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, buttons: buttons),
                Expanded(child: body),
                ?footer,
              ],
            ),
            if (onResize case final resize?)
              PositionedDirectional(
                top: 0,
                bottom: 0,
                end: 0,
                width: 8,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: Semantics(
                    label: AppLocalizations.of(context).sidebarResize,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragUpdate: (d) => resize(d.delta.dx),
                      onHorizontalDragEnd: (_) => onResizeEnd?.call(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, {required List<Widget> buttons}) =>
      switch (heading) {
        SidebarTitle(:final child) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: Spacing.md),
                // At least the buttons' height and centred in it, so the
                // title sits level with them.
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: child,
                  ),
                ),
              ),
            ),
            ...buttons,
          ],
        ),
        SidebarBanner(:final child) => LayoutBuilder(
          builder: (context, box) {
            final corner = buttons.length * kMinInteractiveDimension;
            // Centred across the whole width while the middle, between the
            // buttons and their mirror, holds it; on a narrower sidebar it
            // starts under them.
            final under =
                box.maxWidth - 2 * corner < 2 * kMinInteractiveDimension;
            return Stack(
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    top: under ? kMinInteractiveDimension : 0,
                  ),
                  child: Center(child: child),
                ),
                PositionedDirectional(
                  top: 0,
                  end: 0,
                  child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
                ),
              ],
            );
          },
        ),
      };

  static SidebarStyle _other(SidebarStyle style) => switch (style) {
    SidebarStyle.squares => SidebarStyle.tree,
    SidebarStyle.tree => SidebarStyle.squares,
  };
}

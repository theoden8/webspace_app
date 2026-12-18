import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/drawer_grid.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// A webspace in the legacy drawer's grid, drawn as a site is there: in a
/// row its glyph beside its name and site count, in a tile its glyph over its
/// name.
class DrawerWebspaceTile extends StatelessWidget {
  const DrawerWebspaceTile({
    super.key,
    required this.webspace,
    required this.siteCount,
    required this.selected,
    required this.onTap,
    this.onMenu,
  });

  final Webspace webspace;
  final int siteCount;
  final bool selected;
  final VoidCallback onTap;

  /// The webspace's menu at a global position, from a long press or a
  /// secondary click; none for a tile that has no menu.
  final ValueChanged<Offset>? onMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = AppLocalizations.of(
      context,
    ).webspacesListSiteCount(siteCount);
    return Semantics(
      selected: selected,
      button: true,
      label: '${webspace.name}, $count',
      excludeSemantics: true,
      onLongPress: switch (onMenu) {
        final menu? => () => menu(_centre(context)),
        null => null,
      },
      child: GestureDetector(
        onLongPressStart: switch (onMenu) {
          final menu? => (press) => menu(press.globalPosition),
          null => null,
        },
        onSecondaryTapUp: switch (onMenu) {
          final menu? => (tap) => menu(tap.globalPosition),
          null => null,
        },
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.xl),
          onTap: onTap,
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = DrawerGrid.isWide(box.biggest);
              return Container(
                decoration: selected ? DrawerGrid.selected(theme) : null,
                padding: DrawerGrid.inset(wide: wide),
                child: wide
                    ? Row(
                        children: [
                          _glyph(theme, box: 36, radius: Radii.lg),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  webspace.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13),
                                ),
                                Text(
                                  count,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _glyph(theme, box: 48, radius: Radii.xl),
                          const SizedBox(height: 4),
                          Flexible(
                            child: Text(
                              webspace.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// The tile's centre on screen, where a screen reader's long press opens
  /// the menu.
  static Offset _centre(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    return box == null
        ? Offset.zero
        : box.localToGlobal(box.size.center(Offset.zero));
  }

  Widget _glyph(
    ThemeData theme, {
    required double box,
    required double radius,
  }) => Container(
    width: box,
    height: box,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      color: theme.colorScheme.surfaceContainerHighest,
    ),
    child: Icon(
      webspace.glyph?.icon ?? Icons.workspaces,
      size: box * 0.6,
      color: selected ? theme.colorScheme.secondary : null,
    ),
  );
}

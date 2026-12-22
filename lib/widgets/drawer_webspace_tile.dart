import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/corner_menu.dart';
import 'package:webspace/widgets/drawer_grid.dart';
import 'package:webspace/widgets/launcher_lift.dart';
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

  /// The webspace's menu at a global position, from its corner dots, or
  /// from a hold let go in place where the dots do not fit; a tile with one
  /// lifts as a launcher's icon does, in its [LauncherGrid] (WEBSPACE-023).
  final ValueChanged<Offset>? onMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = AppLocalizations.of(
      context,
    ).webspacesListSiteCount(siteCount);
    final content = LayoutBuilder(
      builder: (context, box) {
        final wide = DrawerGrid.isWide(box.biggest);
        return Container(
          decoration: selected
              ? DrawerGrid.selected(theme)
              : DrawerGrid.card(theme),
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
    );
    return Semantics(
      selected: selected,
      label: '${webspace.name}, $count',
      child: switch (onMenu) {
        final menu? => LayoutBuilder(
          builder: (context, box) => CornerMenu.over(
            LauncherLift<WebspaceId>(
              data: webspace.id,
              onOpen: onTap,
              onMenu: menu,
              inPlace: CornerMenu.fits(box.biggest)
                  ? LiftInPlace.goesBack
                  : LiftInPlace.opensMenu,
              child: ExcludeSemantics(child: content),
            ),
            size: box.biggest,
            onMenu: menu,
          ),
        ),
        null => Semantics(
          button: true,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.xl),
            onTap: onTap,
            child: content,
          ),
        ),
      },
    );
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

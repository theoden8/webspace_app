import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// A webspace as the legacy design lists it: a card with its glyph, its name
/// and how many sites it holds, tinted and checked while selected, with any
/// [actions] before the check, in the legacy webspace list. A card is as
/// tall in List as packed in Automatic ([extentOf]), so a layout changes
/// where cards go, never their size (WEBSPACE-023).
class WebspaceCard extends StatelessWidget {
  const WebspaceCard({
    super.key,
    required this.webspace,
    required this.siteCount,
    required this.selected,
    required this.onTap,
    this.actions = const [],
    this.margin = defaultMargin,
  });

  /// The space around a card in List: the cards' edges line up with the
  /// search field.
  static const defaultMargin = EdgeInsets.symmetric(
    horizontal: 16,
    vertical: 8,
  );

  /// A card's height with its [margin]'s top and bottom: its tile's two
  /// lines and their padding, as they grow with the system text size, and
  /// never under the tile's own two-line height.
  static double extentOf(BuildContext context) {
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    double line(TextStyle? style) =>
        scale.scale(style!.fontSize!) * (style.height ?? 1);
    final tile = [
      72 + theme.visualDensity.baseSizeAdjustment.dy,
      line(theme.textTheme.bodyLarge) + line(theme.textTheme.bodyMedium) + 16,
    ].reduce((a, b) => a > b ? a : b);
    return tile + defaultMargin.vertical;
  }

  final Webspace webspace;
  final int siteCount;
  final bool selected;

  /// Null where something around the card takes its taps (a lift).
  final VoidCallback? onTap;
  final List<Widget> actions;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: webspace.name,
      button: true,
      enabled: true,
      child: Card(
        margin: margin,
        // The tint goes on the tile: a translucent card colour
        // lets the card's own shadow show through it.
        clipBehavior: Clip.antiAlias,
        elevation: selected ? 4 : 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: extentOf(context) - defaultMargin.vertical,
          ),
          child: ListTile(
            tileColor: selected
                ? scheme.secondary.withValues(alpha: 0.15)
                : null,
            leading: Icon(
              webspace.glyph?.icon ?? Icons.workspaces,
              color: selected ? scheme.secondary : null,
            ),
            title: Text(
              webspace.name,
              style: TextStyle(
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            subtitle: Text(loc.webspacesListSiteCount(siteCount)),
            onTap: onTap,
            trailing: actions.isEmpty && !selected
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ...actions,
                      if (selected)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: 4,
                            end: 8,
                          ),
                          child: Icon(
                            Icons.check_circle,
                            color: scheme.secondary,
                            size: 20,
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

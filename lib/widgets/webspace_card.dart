import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// A webspace as the legacy design lists it: a card with its glyph, its name
/// and how many sites it holds, tinted and checked while selected, with any
/// [actions] before the check. The legacy webspace list and the sidebar's
/// webspaces level in that design both draw it (WEBSPACE-021).
class WebspaceCard extends StatelessWidget {
  const WebspaceCard({
    super.key,
    required this.webspace,
    required this.siteCount,
    required this.selected,
    required this.onTap,
    this.actions = const [],
  });

  final Webspace webspace;
  final int siteCount;
  final bool selected;
  final VoidCallback onTap;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: webspace.name,
      button: true,
      enabled: true,
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        // The tint goes on the tile: a translucent card colour
        // lets the card's own shadow show through it.
        clipBehavior: Clip.antiAlias,
        elevation: selected ? 4 : 1,
        child: ListTile(
          tileColor: selected ? scheme.secondary.withValues(alpha: 0.15) : null,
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
    );
  }
}

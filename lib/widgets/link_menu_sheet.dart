import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';

/// What the user picked in [showLinkMenu]: one of its new tab rows, or an
/// action every link has.
sealed class LinkMenuChoice {}

/// The new tab row at [row] of those the sheet was given.
final class LinkMenuNewTabChoice implements LinkMenuChoice {
  const LinkMenuNewTabChoice({required this.row});
  final int row;

  @override
  bool operator ==(Object other) =>
      other is LinkMenuNewTabChoice && other.row == row;

  @override
  int get hashCode => row.hashCode;
}

enum LinkMenuAction implements LinkMenuChoice { open, copy, share }

/// A new tab row of the sheet: what it says, whether it is enabled, and what
/// it says under itself (why it is off).
typedef LinkMenuNewTab = ({
  String Function(AppLocalizations loc) title,
  bool enabled,
  String? Function(AppLocalizations loc) note,
});

/// The sheet a long press on a link opens: the link, then open it in a new
/// tab as each of [newTabs] says, open it as a tap would, copy it, or share
/// it. A site without tabs passes no rows.
Future<LinkMenuChoice?> showLinkMenu(
  BuildContext context, {
  required String url,
  required List<LinkMenuNewTab> newTabs,
}) {
  final loc = AppLocalizations.of(context);
  return showModalBottomSheet<LinkMenuChoice>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                url,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ),
            for (final (i, row) in newTabs.indexed)
              ListTile(
                enabled: row.enabled,
                leading: const Icon(Icons.tab),
                title: Text(row.title(loc)),
                subtitle: switch (row.note(loc)) {
                  final note? => Text(note),
                  null => null,
                },
                onTap: () => Navigator.of(ctx).pop(LinkMenuNewTabChoice(row: i)),
              ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: Text(loc.commonOpen),
              onTap: () => Navigator.of(ctx).pop(LinkMenuAction.open),
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: Text(loc.commonCopy),
              onTap: () => Navigator.of(ctx).pop(LinkMenuAction.copy),
            ),
            ListTile(
              leading: const Icon(Icons.share),
              title: Text(loc.commonShare),
              onTap: () => Navigator.of(ctx).pop(LinkMenuAction.share),
            ),
          ],
        ),
      ),
    ),
  );
}

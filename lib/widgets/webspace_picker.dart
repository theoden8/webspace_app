import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/webspace_card.dart';
import 'package:webspace/widgets/webspace_group_tile.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// Which design's webspaces screen the picker is a small copy of.
enum PickerLook {
  /// The library's folders: a cluster of each webspace's site icons.
  library,

  /// The legacy webspace list's cards.
  legacy,
}

/// The webspaces, as a level of the sidebar or the drawer its header's
/// selector opens (WEBSPACE-021): a way back to the sites listed, then each
/// webspace drawn as the design's own webspaces screen draws it, the current
/// one marked.
class WebspacePicker extends StatelessWidget {
  const WebspacePicker({
    super.key,
    required this.look,
    required this.webspaces,
    required this.current,
    required this.sitesOf,
    required this.onChoose,
    required this.onBack,
  });

  final PickerLook look;
  final List<Webspace> webspaces;
  final Webspace? current;
  final List<WebViewModel> Function(Webspace webspace) sitesOf;
  final ValueChanged<Webspace> onChoose;
  final VoidCallback onBack;

  /// The widest a folder's column grows before another fits.
  static const double _folderColumn = 112;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    const bold = TextStyle(fontWeight: FontWeight.bold);
    // Its own ink, over the sidebar's coloured panel.
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: const Key('webspace_picker_back'),
            leading: Icon(
              Icons.arrow_back,
              semanticLabel: MaterialLocalizations.of(
                context,
              ).backButtonTooltip,
            ),
            title: switch (current) {
              final ws? => WebspaceName(ws, style: bold),
              null => Text(loc.homeNoWebspace, style: bold),
            },
            onTap: onBack,
          ),
          const Divider(height: 1),
          Expanded(
            child: switch (look) {
              PickerLook.library => _folders(context),
              PickerLook.legacy => _cards(),
            },
          ),
        ],
      ),
    );
  }

  Widget _folders(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const pad = Spacing.sm;
      final inner = box.maxWidth - 2 * pad;
      final columns = math.max(2, (inner / _folderColumn).floor());
      final cell = inner / columns;
      return GridView.builder(
        padding: const EdgeInsets.all(pad),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: Spacing.md,
          mainAxisExtent: WebspaceGroupTile.extentFor(
            textScaler: MediaQuery.textScalerOf(context),
            textTheme: Theme.of(context).textTheme,
            width: cell,
          ),
        ),
        itemCount: webspaces.length,
        itemBuilder: (context, index) {
          final ws = webspaces[index];
          return WebspaceGroupTile(
            key: Key('webspace_pick_${ws.id}'),
            webspace: ws,
            sites: sitesOf(ws),
            selected: ws.id == current?.id,
            onOpen: () => onChoose(ws),
            onMenu: null,
          );
        },
      );
    },
  );

  Widget _cards() => ListView(
    padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
    children: [
      for (final ws in webspaces)
        WebspaceCard(
          key: Key('webspace_pick_${ws.id}'),
          webspace: ws,
          siteCount: sitesOf(ws).length,
          selected: ws.id == current?.id,
          onTap: () => onChoose(ws),
        ),
    ],
  );
}

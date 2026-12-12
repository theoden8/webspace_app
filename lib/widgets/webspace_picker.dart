import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// The webspaces, as a level of the sidebar or the drawer its header's
/// selector opens (WEBSPACE-021): a way back to the sites listed, then each
/// webspace with its glyph, its name and how many sites it holds, the
/// current one checked.
class WebspacePicker extends StatelessWidget {
  const WebspacePicker({
    super.key,
    required this.webspaces,
    required this.current,
    required this.siteCount,
    required this.onChoose,
    required this.onBack,
  });

  final List<Webspace> webspaces;
  final Webspace? current;
  final int Function(Webspace webspace) siteCount;
  final ValueChanged<Webspace> onChoose;
  final VoidCallback onBack;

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
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final ws in webspaces)
                  ListTile(
                    key: Key('webspace_pick_${ws.id}'),
                    selected: ws.id == current?.id,
                    title: WebspaceName(ws),
                    subtitle: Text(loc.webspacesListSiteCount(siteCount(ws))),
                    trailing: ws.id == current?.id
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => onChoose(ws),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

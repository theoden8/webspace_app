import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/launcher_row.dart';
import 'package:webspace/widgets/library_level.dart';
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
/// one marked. In the library design they follow the library's layout for
/// its webspaces, with its switch beside the way back.
class WebspacePicker extends StatefulWidget {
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

  @override
  State<WebspacePicker> createState() => _WebspacePickerState();
}

class _WebspacePickerState extends State<WebspacePicker>
    with SingleTickerProviderStateMixin {
  late final LibraryLayoutMotion _layout;

  @override
  void initState() {
    super.initState();
    _layout = LibraryLayoutMotion(
      pref: AppPref.libraryWebspaceLayout,
      vsync: this,
      still: () => ReducedMotion.of(context),
    );
  }

  @override
  void dispose() {
    _layout.dispose();
    super.dispose();
  }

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
            title: switch (widget.current) {
              final ws? => WebspaceName(ws, style: bold),
              null => Text(loc.homeNoWebspace, style: bold),
            },
            trailing: switch (widget.look) {
              PickerLook.library => LibraryLayoutSwitch(layout: _layout),
              PickerLook.legacy => null,
            },
            onTap: widget.onBack,
          ),
          const Divider(height: 1),
          Expanded(
            child: switch (widget.look) {
              PickerLook.library => _folders(context),
              PickerLook.legacy => _rows(context),
            },
          ),
        ],
      ),
    );
  }

  Widget _folders(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final level = LibraryLevel(
      rowExtent: LauncherMorphTile.rowExtentFor(context),
      iconExtent: (column) => WebspaceGroupTile.extentFor(
        textScaler: scaler,
        textTheme: Theme.of(context).textTheme,
        width: column,
      ),
      iconColumnMin: LibraryStyle.iconColumnMin(scaler),
      fill: LibraryStyle.packedFillOf(MediaQuery.sizeOf(context)),
      // The library's home spacing, scaled to a sidebar.
      icons: const (
        padding: EdgeInsets.fromLTRB(
          Spacing.sm,
          Spacing.lg,
          Spacing.sm,
          Spacing.lg,
        ),
        across: Spacing.sm,
        down: Spacing.sm,
      ),
      rows: const (
        padding: EdgeInsets.symmetric(vertical: Spacing.sm),
        across: 0,
        down: 0,
      ),
    );
    final webspaces = widget.webspaces;
    return LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: _layout.animation,
        builder: (context, _) {
          final placing = _layout.placing(
            count: webspaces.length,
            room: level.room(width: box.maxWidth, height: box.maxHeight),
          );
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: level.padding(placing),
                sliver: SliverGrid.builder(
                  gridDelegate: level.morph(placing, width: box.maxWidth),
                  itemCount: webspaces.length,
                  itemBuilder: (context, index) {
                    final ws = webspaces[index];
                    return WebspaceGroupTile(
                      key: Key('webspace_pick_${ws.id}'),
                      list: placing.list,
                      webspace: ws,
                      sites: widget.sitesOf(ws),
                      selected: ws.id == widget.current?.id,
                      onOpen: () => widget.onChoose(ws),
                      onMenu: null,
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// The legacy design's webspaces, a compact row each, as its sidebar
  /// lists sites: the glyph, the name and how many sites it holds.
  Widget _rows(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final accent = theme.colorScheme.secondary;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
      children: [
        for (final ws in widget.webspaces)
          ListTile(
            key: Key('webspace_pick_${ws.id}'),
            dense: true,
            minTileHeight: kMinInteractiveDimension,
            selected: ws.id == widget.current?.id,
            selectedColor: accent,
            selectedTileColor: accent.withValues(alpha: 0.15),
            leading: Icon(ws.glyph?.icon ?? Icons.workspaces),
            title: Text(ws.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Text(
              loc.webspacesListSiteCount(widget.sitesOf(ws).length),
              style: theme.textTheme.bodySmall,
            ),
            onTap: () => widget.onChoose(ws),
          ),
      ],
    );
  }
}

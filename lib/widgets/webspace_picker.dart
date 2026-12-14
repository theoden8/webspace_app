import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/drawer_grid.dart';
import 'package:webspace/widgets/launcher_row.dart';
import 'package:webspace/widgets/library_level.dart';
import 'package:webspace/widgets/sidebar_top.dart';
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
    required this.top,
    required this.look,
    required this.webspaces,
    required this.current,
    required this.sitesOf,
    required this.onChoose,
    required this.onBack,
  });

  /// In one row the header above already names the webspace, so the way
  /// back names where it leads, the webspaces, instead.
  final SidebarTop top;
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

  /// A swipe to the right goes back to the sites, as the way back does (a
  /// screen reader's is that row). It listens to the pointer rather than
  /// taking part in the gesture arena, so the drawer's own swipe to close and
  /// the lists' scrolling keep theirs.
  static const _swipeBack = 64.0;
  ({int pointer, Offset from})? _swipe;

  void _swipeMoved(PointerMoveEvent move) {
    final swipe = _swipe;
    if (swipe == null || swipe.pointer != move.pointer) return;
    final moved = move.position - swipe.from;
    if (moved.dx < _swipeBack) return;
    _swipe = null;
    if (moved.dy.abs() * 2 < moved.dx) widget.onBack();
  }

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
    return Listener(
      onPointerDown: (down) =>
          _swipe = (pointer: down.pointer, from: down.position),
      onPointerMove: _swipeMoved,
      onPointerCancel: (_) => _swipe = null,
      child: Material(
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
            title: switch ((widget.top, widget.current)) {
              (SidebarTop.oneRow, _) => Text(loc.libraryWebspaces, style: bold),
              (SidebarTop.stacked, final ws?) => WebspaceName(ws, style: bold),
              (SidebarTop.stacked, null) =>
                Text(loc.homeNoWebspace, style: bold),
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
              PickerLook.legacy => _tiles(),
            },
          ),
        ],
      ),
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

  /// The legacy design's webspaces as its drawer lays out sites: a row each
  /// while they fit, else packed into tiles (WEBSPACE-021).
  Widget _tiles() => LayoutBuilder(
    builder: (context, box) {
      final webspaces = widget.webspaces;
      final grid = DrawerGrid.of(
        context,
        count: webspaces.length,
        height: box.maxHeight,
      );
      return GridView.builder(
        padding: DrawerGrid.padding,
        gridDelegate: grid.delegate,
        itemCount: webspaces.length,
        itemBuilder: (context, index) {
          final ws = webspaces[index];
          return _WebspaceTile(
            key: Key('webspace_pick_${ws.id}'),
            webspace: ws,
            siteCount: widget.sitesOf(ws).length,
            selected: ws.id == widget.current?.id,
            onTap: () => widget.onChoose(ws),
          );
        },
      );
    },
  );
}

/// A webspace in the legacy drawer's grid, drawn as a site is there: in a
/// row its glyph beside its name and site count, in a tile its glyph over its
/// name.
class _WebspaceTile extends StatelessWidget {
  const _WebspaceTile({
    super.key,
    required this.webspace,
    required this.siteCount,
    required this.selected,
    required this.onTap,
  });

  final Webspace webspace;
  final int siteCount;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = AppLocalizations.of(context).webspacesListSiteCount(siteCount);
    return Semantics(
      selected: selected,
      button: true,
      label: '${webspace.name}, $count',
      excludeSemantics: true,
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

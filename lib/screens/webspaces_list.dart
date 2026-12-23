import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/services/webspace_selection_engine.dart';
import 'package:webspace/settings/library_layout.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/widgets/accent_logo.dart';
import 'package:webspace/widgets/drawer_grid.dart';
import 'package:webspace/widgets/corner_menu.dart';
import 'package:webspace/widgets/launcher_grid.dart';
import 'package:webspace/widgets/launcher_lift.dart';
import 'package:webspace/widgets/launcher_slot.dart';
import 'package:webspace/widgets/library_level.dart';
import 'package:webspace/widgets/library_search.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/site_list_menu.dart';
import 'package:webspace/widgets/webspace_card.dart';

enum _WebspaceAction { edit, delete }

/// The Drawer design's webspaces (WEBSPACE-023): a search over the webspaces
/// and the sites, and the webspaces as cards, a row each, or Automatic, a
/// row each while they fit the screen's height and else packed into tiles as
/// the drawer packs its sites, by the switch the library's home has.
class WebspacesListScreen extends StatefulWidget {
  final List<Webspace> webspaces;
  final WebspaceId? selectedWebspaceId;
  final List<WebViewModel> sites;
  final AccentColor accentColor;
  final bool Function(WebViewModel site) showsTabCount;
  final Function(Webspace) onSelectWebspace;
  final Function() onAddWebspace;
  final Function(Webspace) onEditWebspace;
  final Function(Webspace) onDeleteWebspace;
  final Function(int oldIndex, {required int newIndex})? onReorder;
  final ValueChanged<WebViewModel> onOpenSite;
  final void Function(
    BuildContext context, {
    required WebViewModel site,
    required Offset position,
  })
  onSiteMenu;

  const WebspacesListScreen({
    super.key,
    required this.webspaces,
    this.selectedWebspaceId,
    required this.sites,
    required this.accentColor,
    required this.showsTabCount,
    required this.onSelectWebspace,
    required this.onAddWebspace,
    required this.onEditWebspace,
    required this.onDeleteWebspace,
    this.onReorder,
    required this.onOpenSite,
    required this.onSiteMenu,
  });

  @override
  State<WebspacesListScreen> createState() => _WebspacesListScreenState();
}

class _WebspacesListScreenState extends State<WebspacesListScreen>
    with SingleTickerProviderStateMixin {
  final _search = TextEditingController();
  late final LibraryLayoutMotion _layout;

  @override
  void initState() {
    super.initState();
    _layout = LibraryLayoutMotion(
      pref: AppPref.libraryWebspaceLayout,
      vsync: this,
      still: () => ReducedMotion.of(context),
      offers: (layout) => layout.inDrawer,
    );
  }

  @override
  void dispose() {
    _layout.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final query = LibraryQuery(_search.text);
    final webspaces = widget.webspaces.where(query.names).toList();
    final sites = query.isEmpty
        ? const <WebViewModel>[]
        : widget.sites.where(query.finds).toList();
    const maxWidth = 600.0;
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(box.maxWidth, maxWidth);
        return Center(
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _layout.animation,
              AppPref.libraryWebspaceLayout.listenable,
            ]),
            builder: (context, _) => CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      SizedBox(height: 32),
                      AccentLogo(
                        accentColor: widget.accentColor,
                        size: 80,
                        brightness: theme.brightness,
                      ),
                      SizedBox(height: 24),
                      // The switch sits beside the title's last lines, at
                      // the search field's right end, so it adds no height;
                      // the title keeps clear of it on both sides.
                      Stack(
                        children: [
                          SizedBox(
                            width: double.infinity,
                            child: Column(
                              children: [
                                Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: _switchClearance,
                                  ),
                                  child: Text(
                                    loc.webspacesListSelectTitle,
                                    style: theme.textTheme.headlineMedium,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                                SizedBox(height: 8),
                                Text(
                                  _selectedName(loc),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PositionedDirectional(
                            end: Spacing.lg,
                            bottom: 0,
                            child: LibraryLayoutSwitch(layout: _layout),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Spacing.lg,
                          vertical: Spacing.lg,
                        ),
                        child: LibrarySearchField(
                          controller: _search,
                          onChanged: () => setState(() {}),
                        ),
                      ),
                      if (widget.webspaces.isEmpty)
                        _note(context, text: loc.webspacesListEmpty)
                      else if (webspaces.isEmpty && sites.isEmpty)
                        _note(context, text: loc.libraryNoResults),
                      SizedBox(height: 8),
                    ],
                  ),
                ),
                if (!query.isEmpty && webspaces.isNotEmpty)
                  _heading(context, text: loc.libraryWebspaces),
                if (webspaces.isNotEmpty)
                  ..._webspaces(
                    context,
                    webspaces: webspaces,
                    width: width,
                    height: box.maxHeight,
                    reorder: query.isEmpty ? widget.onReorder : null,
                  ),
                if (sites.isNotEmpty) ...[
                  _heading(context, text: loc.librarySites),
                  _sites(
                    context,
                    sites: sites,
                    width: width,
                    height: box.maxHeight,
                  ),
                ],
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      SizedBox(height: 16),
                      Semantics(
                        label: loc.webspacesListCreateButton,
                        button: true,
                        enabled: true,
                        child: ElevatedButton.icon(
                          onPressed: widget.onAddWebspace,
                          icon: Icon(Icons.add),
                          label: Text(loc.webspacesListCreateButton),
                          style: ElevatedButton.styleFrom(
                            padding: EdgeInsets.symmetric(
                              horizontal: 32,
                              vertical: 16,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: 32),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      },
    );
  }

  String _selectedName(AppLocalizations loc) {
    final selected = widget.selectedWebspaceId;
    if (selected == null) return loc.webspacesListNoneSelected;
    for (final ws in widget.webspaces) {
      if (ws.id == selected) return ws.name;
    }
    return loc.webspacesListUnknownName;
  }

  Widget _note(BuildContext context, {required String text}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 8.0),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium,
    ),
  );

  Widget _heading(BuildContext context, {required String text}) =>
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(
          Spacing.lg,
          Spacing.md,
          Spacing.lg,
          Spacing.xs,
        ),
        sliver: SliverToBoxAdapter(
          child: Text(text, style: Theme.of(context).textTheme.titleSmall),
        ),
      );

  /// How far the title keeps from each side, clear of the layout switch.
  static final _switchClearance =
      Spacing.lg +
      LibraryStyle.layoutSwitchSegment.width * 2 +
      LibraryStyle.layoutSwitchInset * 2 +
      Spacing.sm;

  /// A grid's sides here line up with the search field and the cards.
  static final _gridEdges = DrawerGrid.padding.copyWith(
    left: Spacing.lg,
    right: Spacing.lg,
  );

  int _siteCount(Webspace webspace) =>
      webspace.isAll ? widget.sites.length : webspace.siteIndices.length;

  /// [webspaces] as cards while the layout is List or they fit [height] a
  /// row each, else as tiles.
  List<Widget> _webspaces(
    BuildContext context, {
    required List<Webspace> webspaces,
    required double width,
    required double height,
    required void Function(int oldIndex, {required int newIndex})? reorder,
  }) {
    // Automatic keeps a card a row while they all fit, then packs the same
    // cards side by side, as many as the width takes, and scrolls.
    final extent = WebspaceCard.extentOf(context);
    final across = ((width - _packedEdge * 2) / _packedCardMinWidth)
        .floor()
        .clamp(2, 4)
        .toInt();
    int columns(LibraryLayout layout) => switch (layout) {
      LibraryLayout.list => 1,
      LibraryLayout.auto || LibraryLayout.grid =>
        webspaces.length * extent <= height ? 1 : across,
    };
    final to = columns(_layout.mode);
    final from = columns(_layout.from);
    final at = _layout.animation.value;
    // A layout change glides each card from where the old layout put it to
    // where the new one does, at the same height (WEBSPACE-024).
    final moving = at < 1 && from != to;
    if (!moving && to == 1) {
      return [_cards(context, webspaces: webspaces, reorder: reorder)];
    }
    SliverGridDelegateWithFixedCrossAxisCount laidOut(int across) =>
        SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: across,
          mainAxisExtent: extent,
        );
    final listness = from == 1 ? 1 - at : at;
    final ids = [for (final ws in webspaces) ws.id];
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: _packedEdge),
        sliver: LauncherGrid<WebspaceId>(
          order: ids,
          fixed: (id) => id == WebspaceId.all,
          onMove: reorder == null
              ? null
              : (id, {required to}) {
                  final drop = WebspaceSelectionEngine.gridDrop(
                    widget.webspaces,
                    id: id,
                    onto: ids[to],
                  );
                  if (drop != null) reorder(drop.from, newIndex: drop.to);
                },
          builder: (context, {required places}) => SliverGrid.builder(
            gridDelegate: moving
                ? LauncherMorph(from: laidOut(from), to: laidOut(to), at: at)
                : laidOut(to),
            itemCount: places.length,
            findChildIndexCallback: (key) {
              final at = key is ValueKey ? places.indexOf(key.value) : -1;
              return at < 0 ? null : at;
            },
            itemBuilder: (context, index) {
              final ws = webspaces.firstWhere((w) => w.id == places[index]);
              return KeyedSubtree(
                key: ValueKey(ws.id),
                child: LauncherCell<WebspaceId>(
                  index: index,
                  child: LauncherSlot(
                    morphing: moving,
                    child: moving
                        ? _morphingCard(ws, listness: listness)
                        : _packedCard(ws),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ];
  }

  /// A packed webspace: the List's card, its Edit and Delete behind the
  /// corner dots, a hold moving it (WEBSPACE-023).
  Widget _packedCard(Webspace ws) {
    final selected = ws.id == widget.selectedWebspaceId;
    void open() => widget.onSelectWebspace(ws);
    if (ws.isAll) {
      return WebspaceCard(
        key: Key(ws.id),
        webspace: ws,
        siteCount: _siteCount(ws),
        selected: selected,
        onTap: open,
        margin: _packedMargin,
      );
    }
    void menu(Offset at) => _webspaceMenu(ws, position: at);
    return Stack(
      children: [
        LauncherLift<WebspaceId>(
          data: ws.id,
          onOpen: open,
          onMenu: menu,
          inPlace: LiftInPlace.goesBack,
          child: WebspaceCard(
            key: Key(ws.id),
            webspace: ws,
            siteCount: _siteCount(ws),
            selected: selected,
            onTap: null,
            margin: _packedMargin,
          ),
        ),
        PositionedDirectional(
          top: _packedMargin.top,
          end: _packedMargin.right,
          child: CornerMenu(onMenu: menu),
        ),
      ],
    );
  }

  /// A card on its way between List and Automatic: List's Edit and Delete
  /// shown by [listness], the corner dots by the rest, neither taking taps
  /// until it lands.
  Widget _morphingCard(Webspace ws, {required double listness}) {
    final loc = AppLocalizations.of(context);
    Widget icon(IconData data, {required String label}) => SizedBox.square(
      dimension: 40,
      child: Icon(data, size: 20, semanticLabel: label),
    );
    return IgnorePointer(
      child: Stack(
        children: [
          WebspaceCard(
            key: Key(ws.id),
            webspace: ws,
            siteCount: _siteCount(ws),
            selected: ws.id == widget.selectedWebspaceId,
            onTap: null,
            margin: _packedMargin,
            actions: [
              if (!ws.isAll)
                Opacity(
                  opacity: listness,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      icon(Icons.edit, label: loc.commonEdit),
                      icon(Icons.delete, label: loc.commonDelete),
                    ],
                  ),
                ),
            ],
          ),
          if (!ws.isAll)
            PositionedDirectional(
              top: _packedMargin.top,
              end: _packedMargin.right,
              child: Opacity(
                opacity: 1 - listness,
                child: CornerMenu(onMenu: (_) {}),
              ),
            ),
        ],
      ),
    );
  }

  /// Packed cards line up with the search field and the List's cards, with
  /// the List's space between them down and half of it across.
  static const _packedMargin = EdgeInsets.symmetric(
    horizontal: Spacing.xs,
    vertical: Spacing.sm,
  );
  static const _packedEdge = Spacing.md;
  static const _packedCardMinWidth = LibraryStyle.packedCardMinWidth;

  Future<void> _webspaceMenu(
    Webspace webspace, {
    required Offset position,
  }) async {
    final loc = AppLocalizations.of(context);
    final action = await showLauncherMenu<_WebspaceAction>(
      context,
      position: position,
      items: [
        (
          value: _WebspaceAction.edit,
          icon: Icons.edit,
          label: loc.commonEdit,
          destructive: false,
        ),
        (
          value: _WebspaceAction.delete,
          icon: Icons.delete,
          label: loc.commonDelete,
          destructive: true,
        ),
      ],
    );
    switch (action) {
      case _WebspaceAction.edit:
        widget.onEditWebspace(webspace);
      case _WebspaceAction.delete:
        widget.onDeleteWebspace(webspace);
      case null:
        return;
    }
  }

  Widget _cards(
    BuildContext context, {
    required List<Webspace> webspaces,
    required void Function(int oldIndex, {required int newIndex})? reorder,
  }) {
    final loc = AppLocalizations.of(context);
    // A hold lifts a card on a touch screen, a handle drags it with a mouse,
    // as Flutter's own lists do (WEBSPACE-020).
    final holdToMove = switch (Theme.of(context).platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => true,
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => false,
    };
    Widget action(
      IconData icon, {
      required String tooltip,
      required VoidCallback onPressed,
    }) => IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: 40, minHeight: 40),
      onPressed: onPressed,
    );
    return SliverReorderableList(
      itemBuilder: (context, index) {
        final webspace = webspaces[index];
        final movable = !webspace.isAll && reorder != null;
        final card = WebspaceCard(
          key: Key(webspace.id),
          webspace: webspace,
          siteCount: _siteCount(webspace),
          selected: widget.selectedWebspaceId == webspace.id,
          onTap: () => widget.onSelectWebspace(webspace),
          actions: [
            if (!webspace.isAll) ...[
              action(
                Icons.edit,
                tooltip: loc.commonEdit,
                onPressed: () => widget.onEditWebspace(webspace),
              ),
              action(
                Icons.delete,
                tooltip: loc.commonDelete,
                onPressed: () => widget.onDeleteWebspace(webspace),
              ),
              if (movable && !holdToMove)
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Icon(
                      Icons.drag_handle,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ],
        );
        return holdToMove && movable
            ? ReorderableDelayedDragStartListener(
                key: Key(webspace.id),
                index: index,
                child: card,
              )
            : card;
      },
      itemCount: webspaces.length,
      onReorder: (oldIndex, newIndex) {
        // Don't allow moving "All" webspace (always at index 0)
        if (oldIndex == 0 || newIndex == 0) return;
        reorder?.call(oldIndex, newIndex: newIndex);
      },
    );
  }

  /// The sites a search finds, laid out as the drawer lays out its sites.
  Widget _sites(
    BuildContext context, {
    required List<WebViewModel> sites,
    required double width,
    required double height,
  }) {
    final grid = DrawerGrid.of(
      context,
      count: sites.length,
      width: width,
      height: height,
      entry: DrawerEntry.site,
      edges: _gridEdges,
    );
    return SliverPadding(
      padding: grid.edges,
      sliver: SliverGrid.builder(
        gridDelegate: grid.delegate,
        itemCount: sites.length,
        itemBuilder: (context, index) {
          final site = sites[index];
          return SiteGridTile(
            key: ValueKey(site.siteId),
            site: site,
            listIndex: index,
            selected: false,
            showTabCount: widget.showsTabCount(site) && site.tabs.length > 1,
            onOpen: () {
              FocusScope.of(context).unfocus();
              widget.onOpenSite(site);
            },
            onMenu: (context, {required globalPosition}) => widget.onSiteMenu(
              context,
              site: site,
              position: globalPosition,
            ),
          );
        },
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/accent_logo.dart';
import 'package:webspace/widgets/drawer_grid.dart';
import 'package:webspace/widgets/launcher_grid.dart';
import 'package:webspace/widgets/launcher_slot.dart';
import 'package:webspace/widgets/picker_switch.dart';
import 'package:webspace/widgets/sidebar_top.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/webspace_name.dart';

/// The page's drawer: the selected webspace under the logo, the way back to
/// the webspace list, the webspace's sites as a grid, and Add site.
class SiteDrawer extends StatelessWidget {
  const SiteDrawer({
    super.key,
    required this.top,
    required this.pickerMove,
    required this.accentColor,
    required this.webspace,
    required this.models,
    required this.order,
    required this.current,
    required this.showsTabCount,
    required this.onBackToWebspaces,
    required this.onPick,
    required this.picker,
    required this.onOpen,
    required this.onMenu,
    required this.onReorder,
    required this.onAddSite,
  });

  final SidebarTop top;

  /// How the webspaces move in and out.
  final PickerMove pickerMove;
  final AccentColor accentColor;

  /// Null while no webspace is selected.
  /// The webspace whose sites the drawer lists; none while none is chosen.
  final Webspace? webspace;
  final List<WebViewModel> models;

  /// Positions in [models], in the order the grid shows them.
  final List<int> order;
  final int? current;
  final bool Function(WebViewModel site) showsTabCount;
  final VoidCallback onBackToWebspaces;
  final VoidCallback onPick;

  /// The webspaces to switch to, shown in place of the sites while the
  /// header's selector has it open; null shows the sites.
  final Widget? picker;
  final ValueChanged<WebViewModel> onOpen;
  final void Function(
    BuildContext context, {
    required WebViewModel site,
    required Offset position,
  })
  onMenu;

  /// Null where the view cannot be reordered.
  final void Function(int from, {required int to})? onReorder;
  final VoidCallback onAddSite;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Drawer(
      child: Column(
        children: [
          SafeArea(
            bottom: false,
            // In one row no sidebar buttons follow the selector, so it keeps
            // off the drawer's edge itself.
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                end: top == SidebarTop.oneRow ? 8 : 0,
              ),
              child: SiteDrawerHeader(
                top: top,
                accentColor: accentColor,
                webspace: webspace,
                onBackToWebspaces: onBackToWebspaces,
                picking: picker != null,
                onPick: onPick,
              ),
            ),
          ),
          Expanded(
            child: PickerSwitch(
              move: pickerMove,
              picker: picker,
              sites: webspace == null
                ? Center(child: Text(loc.homeSelectWebspaceToViewSites))
                : () {
                    final filteredIndices = order;
                    if (filteredIndices.isEmpty) {
                      return Center(child: Text(loc.homeNoSitesInWebspace));
                    }

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final itemCount = filteredIndices.length;
                        final grid = DrawerGrid.of(
                          context,
                          count: itemCount,
                          width: constraints.maxWidth,
                          height: constraints.maxHeight,
                          entry: DrawerEntry.site,
                        );

                        final reorder = onReorder;
                        return LauncherGrid<int>(
                          order: [for (var i = 0; i < itemCount; i++) i],
                          fixed: (_) => false,
                          onMove: reorder == null
                              ? null
                              : (from, {required to}) => reorder(from, to: to),
                          builder: (context, {required places}) =>
                              GridView.builder(
                                padding: DrawerGrid.padding,
                                gridDelegate: grid.delegate,
                                itemCount: itemCount,
                                findChildIndexCallback: (key) {
                                  final at = key is ValueKey
                                      ? places.indexWhere(
                                          (p) =>
                                              models[filteredIndices[p]]
                                                  .siteId ==
                                              key.value,
                                        )
                                      : -1;
                                  return at < 0 ? null : at;
                                },
                                itemBuilder: (BuildContext context, int place) {
                                  final listIndex = places[place];
                                  final index = filteredIndices[listIndex];
                                  final site = models[index];
                                  return KeyedSubtree(
                                    key: ValueKey(site.siteId),
                                    child: LauncherCell<int>(
                                      index: place,
                                      child: LauncherSlot(
                                        child: SiteGridTile(
                                          key: Key('site_$index'),
                                          site: site,
                                          listIndex: listIndex,
                                          selected: current == index,
                                          showTabCount:
                                              showsTabCount(site) &&
                                              site.tabs.length > 1,
                                          onOpen: () => onOpen(site),
                                          onMenu:
                                              (
                                                context, {
                                                required globalPosition,
                                              }) => onMenu(
                                                context,
                                                site: site,
                                                position: globalPosition,
                                              ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                        );
                      },
                    );
                  }(),
            ),
          ),
          if (picker == null) AddSiteButton(onAddSite: onAddSite),
          SizedBox(height: 8.0 + MediaQuery.of(context).padding.bottom),
        ],
      ),
    );
  }
}

/// The drawer's header: the logo, a way back to the webspaces, and the
/// selector, the webspace's glyph and name, which opens the list of
/// webspaces to switch to (WEBSPACE-021); the logo over the selector, or
/// beside it in one row (`SidebarTop`). The legacy design's sidebar and the
/// library's keep it too.
class SiteDrawerHeader extends StatelessWidget {
  const SiteDrawerHeader({
    super.key,
    required this.top,
    required this.accentColor,
    required this.webspace,
    required this.onBackToWebspaces,
    required this.picking,
    required this.onPick,
  });

  final SidebarTop top;
  final AccentColor accentColor;
  final Webspace? webspace;
  final VoidCallback onBackToWebspaces;

  /// Whether the webspaces stand in for the sites, which a tap on the
  /// selector puts back.
  final bool picking;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    Widget logo({required double size, required double box}) =>
        Tooltip(
          message: loc.homeBackToWebspaces,
          child: InkWell(
            key: const Key('drawer_back_to_webspaces'),
            customBorder: const CircleBorder(),
            onTap: onBackToWebspaces,
            child: SizedBox.square(
              dimension: box,
              child: Center(
                child: AccentLogo(
                  accentColor: accentColor,
                  size: size,
                  brightness: Theme.of(context).brightness,
                ),
              ),
            ),
          ),
        );
    return switch (top) {
      SidebarTop.stacked => Padding(
          padding: const EdgeInsets.only(top: 8.0, bottom: 4.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              logo(size: 72, box: 80),
              Tooltip(
                message: loc.sidebarChooseWebspace,
                child: InkWell(
                  key: const Key('drawer_webspace_selector'),
                  borderRadius: BorderRadius.circular(Radii.xl),
                  onTap: onPick,
                  child: _selector(loc, end: 4, fill: false),
                ),
              ),
            ],
          ),
        ),
      SidebarTop.oneRow => Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
          child: Row(
            children: [
              logo(size: 32, box: kMinInteractiveDimension),
              const SizedBox(width: 4),
              Expanded(child: _pill(context)),
            ],
          ),
        ),
    };
  }

  /// The selector in one row: bordered, so it reads as the control it is
  /// beside the logo and the sidebar's buttons.
  Widget _pill(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: loc.sidebarChooseWebspace,
      child: Material(
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.xl),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('drawer_webspace_selector'),
          onTap: onPick,
          child: _selector(loc, end: 6, fill: true),
        ),
      ),
    );
  }

  Widget _selector(AppLocalizations loc,
      {required double end, required bool fill}) {
    const bold = TextStyle(fontSize: 14, fontWeight: FontWeight.bold);
    final name = switch (webspace) {
      final ws? => WebspaceName(ws, style: bold),
      null => Text(loc.homeNoWebspace, style: bold),
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 4, end, 4),
        child: Row(
          mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
          children: [
            if (fill) Expanded(child: name) else Flexible(child: name),
            Icon(
              picking ? Icons.arrow_drop_up : Icons.arrow_drop_down,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

/// The drawer's Add Site, which the legacy design's sidebar keeps too.
class AddSiteButton extends StatelessWidget {
  const AddSiteButton({super.key, required this.onAddSite});

  final VoidCallback onAddSite;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
    child: SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: onAddSite,
        icon: Icon(Icons.add),
        label: Text(AppLocalizations.of(context).homeAddSite),
      ),
    ),
  );
}

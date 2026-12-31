/// The tab list of a site, as a bottom sheet.
///
/// Spec: `openspec/changes/inactive-tabs/specs/inactive-tabs/spec.md`
/// (TAB-008). Reached from the app bar's tab-count button and from a tap on
/// the active site's chip in the strip. Rows render in tree order — a tab sits
/// under the tab it was opened from — and say which tabs hold a webview: the
/// active tab of a loaded site does and draws at full strength, every other
/// tab is stored and drawn faded (TAB-011). A long press drags a tab and its
/// subtree to another place in the same site's tree (TAB-015). Each row is
/// marked with the colour of the container it runs in (TAB-018). The This
/// site list is the tree of the site on screen, whatever its tab runs as, and
/// below it every other site's tree that holds a tab running as a site on the
/// branch through that tab (TAB-017), so a tab in another tree and the way
/// back to the one before are both a tap away (TAB-019).
///
/// The widget owns no state beyond which subtrees are collapsed, where a drag
/// would land and the listing the host last handed back: the tab list
/// lives on the `WebViewModel`s and every mutation goes back to the host
/// through the callbacks, which is what keeps the capture/dispose/rebuild walk
/// in one place. Opening a tab, New tab and Web search leave the sheet; a
/// close keeps it up and redraws its rows once the close has landed.
library;

import 'dart:async';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/settings/site_ids.dart';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/add_site.dart' show UnifiedFaviconImage;
import 'package:webspace/services/recently_closed.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/services/tab_list_engine.dart';
import 'package:webspace/services/tab_return_engine.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/fold.dart';
import 'package:webspace/widgets/container_mark.dart';
import 'package:webspace/widgets/site_address.dart';
import 'package:webspace/widgets/site_permission_badges.dart';

/// One site as the sheet needs to see it. The sheet names a site by its
/// model, never a row: the sites can move while the sheet is up.
class TabsSheetSite {
  const TabsSheetSite({
    required this.model,
    required this.isCurrent,
    required this.isLoaded,
    this.inView = true,
    this.tabsOn = true,
  });

  final WebViewModel model;

  /// Whether this site is the one on screen.
  final bool isCurrent;

  /// Whether the site holds a webview right now. The site load policy decides
  /// that (lazy loading, the LRU cap, memory pressure), not the tab list; when
  /// it does, the shown webview is its active tab's, a warm one's is loaded
  /// too, and every other tab is stored (TAB-011).
  final bool isLoaded;

  /// Whether the current webspace shows this site. One it does not show gets
  /// no heading or rows of its own; it is listed so that the tabs in its tree
  /// that run as the site on screen are (TAB-017).
  final bool inView;

  /// Whether the site keeps tabs. One that does not is listed in the
  /// sidebar as a single row that opens it, with nothing to close.
  final bool tabsOn;
}

/// Where the sheet's tree shows: the bottom sheet, the sidebar beside the
/// page, or the drawer a phone opens over it. The sidebar and the drawer
/// list every tree at once and stay up after a pick.
enum TabsSheetHost { sheet, sidebar, drawer }

/// What the sheet lists that a change made from it can move: the sites, and
/// the way back from the tab on screen (TAB-019).
typedef TabsSheetListing = ({List<TabsSheetSite> sites, TabReturn? wayBack});

/// What a close asked from the sheet left: the listing read afresh, and
/// what the close kept for a reopen, if anything (TAB-022).
typedef TabsSheetClosed = ({TabsSheetListing listing, ClosedTabs? kept});

/// A close asked from the sheet. Completes once it has landed.
typedef TabsSheetClose = Future<TabsSheetClosed> Function(WebViewModel site,
    {required TabId tabId});

/// A close taken back from the sheet (TAB-022). Completes once its tabs are
/// back, with the listing read afresh.
typedef TabsSheetReopen = Future<TabsSheetListing> Function(ClosedTabs closed);

/// Running a tab as another site from the sheet (LIR-027): the sites a tab
/// may run as (none hides the choice), and the change, which completes with
/// the listing read afresh once it has landed.
typedef TabsSheetRunAs = ({
  List<WebViewModel> Function(WebViewModel site, {required TabId tabId}) hosts,
  Future<TabsSheetListing> Function(WebViewModel site,
      {required TabId tabId, required WebViewModel host}) run,
});

/// Moving a tab and its subtree to another site from the sheet (LIR-025):
/// the sites it may move to (none hides the choice and refuses a drag onto
/// another site's tree), and the move, placed in the destination's tree as
/// [TabDrop] says, which completes with the listing read afresh once it has
/// landed.
typedef TabsSheetMoveTo = ({
  List<WebViewModel> Function(WebViewModel site, {required TabId tabId}) sites,
  Future<TabsSheetListing> Function(WebViewModel site,
      {required TabId tabId,
      required WebViewModel into,
      required TabDrop drop}) run,
});

class TabsSheet extends StatefulWidget {
  const TabsSheet({
    super.key,
    required this.sites,
    required this.currentIndex,
    required this.onOpenTab,
    required this.onNewTab,
    this.onWebSearch,
    required this.onCloseTab,
    required this.onCloseSubtree,
    this.onReopen,
    this.onMoveTab,
    this.onMoveSite,
    this.runAs,
    this.moveTo,
    this.onSiteMenu,
    this.wayBack,
    this.title,
    this.host = TabsSheetHost.sheet,
  }) : assert(currentIndex >= 0 || title != null,
            'a sheet with no site on screen names what it lists');

  /// Every site with tabs: those the current webspace shows, in display
  /// order, then the rest.
  final List<TabsSheetSite> sites;

  /// Index into [sites] of the site whose tabs open first; -1 when no site
  /// is on screen.
  final int currentIndex;

  /// What the sheet lists when no site is on screen (the library's tab
  /// tree): every tree of [sites], under this title.
  final String? title;

  final void Function(WebViewModel site, {required TabId tabId}) onOpenTab;
  final void Function(WebViewModel site) onNewTab;

  /// Opens web search for the site on screen (LIR-029); null hides it.
  final VoidCallback? onWebSearch;
  final TabsSheetClose onCloseTab;
  final TabsSheetClose onCloseSubtree;

  /// Takes back a close made here, from the bar each close shows (TAB-022);
  /// null shows none.
  final TabsSheetReopen? onReopen;

  /// A tab dragged onto a row or past the last row (TAB-015). Returns whether
  /// the move was made. Null leaves the rows where they are.
  final bool Function(WebViewModel site,
      {required TabId tabId, required TabDrop drop})? onMoveTab;

  /// A site's heading dropped on another's in the All sites view (TAB-016):
  /// the site takes the other's place. Completes with every site in its new
  /// order once the move has landed, or null when it was refused. Null leaves
  /// the headings in place.
  final Future<List<TabsSheetSite>?> Function(SiteId siteId,
      {required SiteId ontoSiteId})? onMoveSite;

  /// Runs a tab as another site (LIR-027), as a screen reader's action on the
  /// row; null offers none.
  final TabsSheetRunAs? runAs;

  /// Moves a tab and its subtree to another site (LIR-025), by a drag or a
  /// screen reader's action; null offers none.
  final TabsSheetMoveTo? moveTo;

  /// The site's own menu, the one its square or its drawer tile opens, at a
  /// long press or a secondary click on a tab's close button; null, none.
  final void Function(
    BuildContext context, {
    required WebViewModel site,
    required Offset position,
  })? onSiteMenu;

  /// The jump Back would undo from the tab on screen (TAB-019): the tab it
  /// came from is marked as where the user was, and its tree is listed.
  final TabReturn? wayBack;

  final TabsSheetHost host;

  @override
  State<TabsSheet> createState() => _TabsSheetState();
}

/// What a row does with a drag: nothing; takes a tab dropped on it, as
/// another site's tree under the site on screen does (TAB-017); or also
/// lifts its own (TAB-015).
enum _Drag { none, lands, lifts }

/// How a row is set: what it does with a drag, whether it keeps a
/// column for collapse chevrons (a flat tree in the sheet has none; the
/// sidebar keeps it on every tab, so its tabs share one edge past their
/// site's name), and whether
/// it stands for a site with one tab (TAB-021).
typedef _RowShape = ({_Drag drag, bool gutter, bool asSite});

/// What a drag carries: the tab, its site, and the ids it may not land in.
class _DraggedTab {
  const _DraggedTab(this.site, {required this.tabId, required this.subtree});

  final WebViewModel site;
  final TabId tabId;
  final Set<String> subtree;
}

/// What a site heading's drag carries.
class _DraggedSite {
  const _DraggedSite(this.siteId);

  final SiteId siteId;
}

class _TabsSheetState extends State<TabsSheet> {
  bool _allSites = false;

  /// [TabsSheet.sites] and [TabsSheet.wayBack] until a change made here
  /// lands: a move can renumber every site and a close can move the tab on
  /// screen, so the host hands back the whole listing.
  late TabsSheetListing _listing = (sites: widget.sites, wayBack: widget.wayBack);

  List<TabsSheetSite> get _sites => _listing.sites;

  late SiteId? _currentId = _currentOf(widget);

  static SiteId? _currentOf(TabsSheet sheet) =>
      sheet.currentIndex >= 0 && sheet.currentIndex < sheet.sites.length
          ? sheet.sites[sheet.currentIndex].model.siteId
          : null;

  /// Whether the tree shows beside the page rather than as the sheet.
  bool get _docked => widget.host != TabsSheetHost.sheet;

  /// Sites the sidebar shows folded to their heading.
  final Set<SiteId> _foldedSites = <SiteId>{};

  @override
  void didUpdateWidget(TabsSheet old) {
    super.didUpdateWidget(old);
    // The sheet is modal and keeps the listing its own changes handed back;
    // the sidebar follows the page, which rebuilds it with each change.
    if (_docked) {
      _listing = (sites: widget.sites, wayBack: widget.wayBack);
      _currentId = _currentOf(widget);
    }
  }
  final Set<String> _collapsed = <String>{};

  /// Other sites' trees shown whole rather than folded around the tabs that
  /// run as the site the list is for.
  final Set<String> _unfolded = <String>{};
  final ScrollController _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final Map<String, GlobalKey> _rowKeys = {};

  /// Where the drag in progress would land: a row's key and zone, or a
  /// site's end-of-list key with no zone.
  String? _dropKey;
  TabDropZone? _dropZone;
  Timer? _autoScroll;

  /// How tightly the rows are set (TAB-021): decided once the comfortable
  /// list has laid out, from whether it scrolls, and held until the scope
  /// changes, so a close never moves the rows under the finger.
  /// The close the sheet offers to take back, and when the offer ends: it
  /// stays while a screen reader drives the app, as an action SnackBar does
  /// (A11Y-015).
  ClosedTabs? _undo;
  Timer? _undoEnds;

  TabRowDensity? _density;
  TabRowDensity get _rows => switch (widget.host) {
        TabsSheetHost.sheet => _density ?? TabRowDensity.comfortable,
        TabsSheetHost.sidebar => TabRowDensity.compact,
        TabsSheetHost.drawer => TabRowDensity.comfortable,
      };
  bool _densityAsked = false;

  void _settleDensity() {
    _densityAsked = false;
    if (!mounted || _density != null) return;
    final scrolls =
        _scroll.hasClients && _scroll.position.maxScrollExtent > 0;
    setState(() => _density =
        scrolls ? TabRowDensity.compact : TabRowDensity.comfortable);
  }

  @override
  void dispose() {
    _undoEnds?.cancel();
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// The site on screen, whose tree This site lists first, whatever the tab
  /// on screen runs as (LIR-018).
  TabsSheetSite? get _site =>
      _sites.where((s) => s.model.siteId == _currentId).firstOrNull;

  List<TabsSheetSite> get _shown => [
        for (final s in _sites)
          if (s.inView) s,
      ];

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final site = _site;
    final title = widget.title;
    if (site == null && title == null) return const SizedBox.shrink();
    if (_docked) return _dockedTree(loc, theme: theme);
    if (_density == null && !_densityAsked) {
      _densityAsked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _settleDensity());
    }
    final scoped = site != null && _shown.length > 1;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _grabHandle(theme),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  Spacing.lg, Spacing.xs, Spacing.sm, 0),
              child: site == null
                  ? SizedBox(
                      height: kMinInteractiveDimension,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          title!,
                          style: theme.textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                  : _header(site, loc: loc, theme: theme),
            ),
            Flexible(
              child: ListView(
                key: _listKey,
                controller: _scroll,
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
                children: [
                  if (site == null || _allSites)
                    ..._allSitesRows(loc, theme: theme)
                  else ...[
                    ..._rowsFor(site, loc: loc, theme: theme),
                    ..._otherTrees(site, loc: loc, theme: theme),
                  ],
                  // The last line, read by whoever reaches the end; it takes
                  // no fixed strip from the rows.
                  Padding(
                    padding: const EdgeInsets.all(Spacing.sm),
                    child: Text(
                      loc.tabsMemoryNote,
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
            AnimatedSwitcher(
              duration: Motion.reveal,
              child: switch (_undo) {
                final kept? => _undoBar(kept, loc: loc, theme: theme),
                null when scoped => Column(
                    key: const ValueKey('scope'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(height: Chrome.hairlineWidth),
                      _scopeSwitch(loc, theme: theme),
                    ],
                  ),
                null => const SizedBox.shrink(),
              },
            ),
          ],
        ),
      ),
    );
  }

  /// The sidebar's or the drawer's tree: every tree at once, scrolling in
  /// the room the host gives it, with the undo bar under it.
  Widget _dockedTree(AppLocalizations loc, {required ThemeData theme}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              key: _listKey,
              controller: _scroll,
              padding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
              children: _allSitesRows(loc, theme: theme),
            ),
          ),
          AnimatedSwitcher(
            duration: Motion.reveal,
            child: switch (_undo) {
              final kept? => _undoBar(kept, loc: loc, theme: theme),
              null => const SizedBox.shrink(),
            },
          ),
        ],
      );

  /// The title, then Web search and New tab. A label that leaves the title
  /// too little room drops to its icon, Web search first, so the row fits a
  /// phone in every locale.
  Widget _header(TabsSheetSite site,
      {required AppLocalizations loc, required ThemeData theme}) {
    return LayoutBuilder(builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      double labelled(String label) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: theme.textTheme.labelLarge),
          textScaler: scaler,
          textDirection: direction,
          maxLines: 1,
        )..layout();
        final width = painter.width;
        painter.dispose();
        // TextButton.icon: 12 start, the icon, 8, the label, 16 end.
        return 36 + IconSizes.action + width;
      }

      const iconOnly = kMinInteractiveDimension;
      const titleRoom = 96.0;
      final search = widget.onWebSearch != null;
      var searchLabel = search;
      var newTabLabel = true;
      double needed() =>
          titleRoom +
          (!search ? 0 : searchLabel ? labelled(loc.webSearchMenu) : iconOnly) +
          (newTabLabel ? labelled(loc.tabsNewTab) : iconOnly);
      if (needed() > constraints.maxWidth) searchLabel = false;
      if (needed() > constraints.maxWidth) newTabLabel = false;

      Widget action(IconData icon, {required String label, required bool withLabel,
              required VoidCallback onPressed}) =>
          withLabel
              ? TextButton.icon(
                  onPressed: _closing(onPressed),
                  icon: Icon(icon, size: IconSizes.action),
                  label: Text(label),
                )
              : IconButton(
                  onPressed: _closing(onPressed),
                  tooltip: label,
                  icon: Icon(icon, size: IconSizes.action),
                  color: theme.colorScheme.primary,
                );

      return Row(
        children: [
          Expanded(
            child: Text(
              loc.tabsSheetTitle(
                  site.model.getDisplayName(), site.model.tabs.length),
              style: theme.textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (search)
            action(Icons.travel_explore, label: loc.webSearchMenu, withLabel: searchLabel,
                onPressed: widget.onWebSearch!),
          action(Icons.add, label: loc.tabsNewTab, withLabel: newTabLabel,
              onPressed: () => widget.onNewTab(site.model)),
        ],
      );
    });
  }

  Widget _grabHandle(ThemeData theme) => Center(
        child: Container(
          width: 36,
          height: Spacing.xs,
          margin: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.xs),
          decoration: BoxDecoration(
            color: theme.dividerColor,
            borderRadius: BorderRadius.circular(Radii.xs),
          ),
        ),
      );

  Widget _scopeSwitch(AppLocalizations loc, {required ThemeData theme}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(
            Spacing.lg, Spacing.xs, Spacing.lg, Spacing.xs),
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: false, label: Text(loc.tabsThisSite)),
            ButtonSegment(value: true, label: Text(loc.tabsAllSites)),
          ],
          selected: {_allSites},
          onSelectionChanged: (s) => setState(() {
            _allSites = s.first;
            _density = null;
          }),
        ),
      );

  List<Widget> _allSitesRows(AppLocalizations loc, {required ThemeData theme}) {
    final out = <Widget>[];
    var afterTree = false;
    for (final s in _shown) {
      // TAB-021: a site with one tab is one row, which names the site as
      // its heading would have; it has nothing to drag within its tree, so
      // a long press on it moves the site (TAB-016).
      // A site with tabs off is one row too, on the tab it shows.
      if (s.model.tabs.length == 1 || !s.tabsOn) {
        if (afterTree && widget.onMoveTab == null) {
          out.add(SizedBox(height: _rows.headingTop));
        }
        final row = _row(s,
            row: TabLifecycleEngine.treeOrder(s.model.tabs).firstWhere(
                (r) => r.tab.id == s.model.activeTabId,
                orElse: () => TabLifecycleEngine.treeOrder(s.model.tabs).first),
            loc: loc,
            theme: theme,
            shape: (drag: _Drag.none, gutter: false, asSite: true));
        final site = widget.onMoveSite == null
            ? row
            : _siteDragAndDrop(s,
                drawn: row, label: s.model.getDisplayName(), theme: theme);
        out.add(widget.onMoveTab == null
            ? site
            : _siteTabTarget(s, drawn: site, theme: theme));
        afterTree = false;
        continue;
      }
      final label =
          loc.tabsSheetTitle(s.model.getDisplayName(), s.model.tabs.length);
      final folded = _docked && _foldedSites.contains(s.model.siteId);
      final heading = _heading(label,
          theme: theme, site: s, fold: _docked ? _siteFold(s) : null);
      final site = widget.onMoveSite == null
          ? heading
          : _siteDragAndDrop(s, drawn: heading, label: label, theme: theme);
      out.add(widget.onMoveTab == null
          ? site
          : _siteTabTarget(s, drawn: site, theme: theme));
      out.add(Fold(
        key: ValueKey(('site rows', s.model.siteId)),
        open: !folded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _rowsFor(s, loc: loc, theme: theme),
        ),
      ));
      afterTree = true;
    }
    return out;
  }

  /// A heading over a site's rows, marked with the site's own container when
  /// it heads that site's tree.
  /// The sidebar's control that folds [site] to its heading and back.
  /// The sidebar's heading folds its site's tabs at a tap. It has no arrow,
  /// so it starts at the edge, as a one-tab site does, and its tabs sit past
  /// their arrow column under it (TAB-034).
  ({bool folded, VoidCallback toggle}) _siteFold(TabsSheetSite site) {
    final id = site.model.siteId;
    return (
      folded: _foldedSites.contains(id),
      toggle: () => setState(() {
        if (!_foldedSites.remove(id)) _foldedSites.add(id);
      }),
    );
  }

  Widget _heading(String label,
      {required ThemeData theme,
      TabsSheetSite? site,
      ({bool folded, VoidCallback toggle})? fold}) {
    final row = Row(
      children: [
        if (site != null) ...[
          ContainerMark(site: site.model),
          const SizedBox(width: Spacing.sm),
        ],
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (site != null) SiteRowBadges(site: site.model),
      ],
    );
    if (fold == null) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
            Spacing.sm, _rows.headingTop, Spacing.sm, _rows.headingBottom),
        child: row,
      );
    }
    final loc = AppLocalizations.of(context);
    return Semantics(
      button: true,
      expanded: !fold.folded,
      onTapHint: fold.folded ? loc.tabsUnfoldSite : loc.tabsFoldSite,
      child: InkWell(
        onTap: fold.toggle,
        child: Padding(
          padding: EdgeInsets.fromLTRB(Spacing.sm, _rows.headingTop,
              Spacing.sm, _rows.headingBottom),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: TapTargets.compact),
            child: row,
          ),
        ),
      ),
    );
  }

  /// TAB-017: after the tree of [site], the site on screen, every other
  /// site's tree, in the current webspace or not, that holds a tab running as
  /// a site on the branch through the tab on screen, folded around those tabs
  /// and in branch order ([TabListEngine]); and the tree holding where the
  /// user was (TAB-019), so the way back is listed too. The rows stay in that
  /// site's tree: a tap opens that site on the tab, a close closes it there,
  /// and they are not dragged from here; a tab of [site] dropped on one, or
  /// on its heading, moves to that site (LIR-025).
  List<Widget> _otherTrees(TabsSheetSite site,
      {required AppLocalizations loc, required ThemeData theme}) {
    final back = _listing.wayBack;
    final listed = TabListEngine.otherTrees(
      containers:
          TabListEngine.branchContainers(_treeOf(site),
              activeTabId: site.model.activeTabId),
      selected: site.model.runningIdentity.siteId,
      others: [
        for (final other in _sites)
          if (other.model.siteId != site.model.siteId) _treeOf(other),
      ],
      keep: (siteId, {required tab}) => back?.leadsBackTo(siteId, tabId: tab.id) ?? false,
    );
    final out = <Widget>[];
    for (final tree in listed) {
      final other = _sites.firstWhere((s) => s.model.siteId == tree.siteId);
      final rows = _unfolded.contains(tree.siteId)
          ? TabLifecycleEngine.treeOrder(other.model.tabs)
          : tree.rows;
      final heading = _heading(loc.tabsInSite(other.model.getDisplayName()),
          theme: theme, site: other);
      out.add(widget.onMoveTab == null
          ? heading
          : _siteTabTarget(other, drawn: heading, theme: theme));
      out.addAll(_rowsOf(other,
          rows: rows,
          loc: loc,
          theme: theme,
          drag: widget.onMoveTab == null ? _Drag.none : _Drag.lands));
      final folded = other.model.tabs.length - rows.length;
      if (folded > 0) out.add(_foldRow(other, count: folded, loc: loc, theme: theme));
    }
    return out;
  }

  TabTree _treeOf(TabsSheetSite s) => TabTree(s.model.siteId,
      tabs: s.model.tabs, runsAs: (t) => (s.model.hostOf(t) ?? s.model).siteId);

  /// The rest of another site's tree, folded away; a tap shows it whole.
  Widget _foldRow(TabsSheetSite other, {required int count, required AppLocalizations loc,
          required ThemeData theme}) =>
      InkWell(
        onTap: () => setState(() => _unfolded.add(other.model.siteId)),
        borderRadius: BorderRadius.circular(Radii.lg),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: _rows.foldPadding),
          child: Row(
            children: [
              const SizedBox(
                width: TapTargets.compact,
                child: Icon(Icons.keyboard_arrow_down, size: IconSizes.inline),
              ),
              Expanded(
                child: Text(
                  loc.tabsMoreInSite(count, other.model.getDisplayName()),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: theme.colorScheme.accentText),
                ),
              ),
            ],
          ),
        ),
      );

  /// A long press lifts a site's heading, or a one-tab site's row
  /// (TAB-021); a drop on another puts the site in that one's place, as the
  /// drawer and the site strip do (TAB-016).
  Widget _siteDragAndDrop(TabsSheetSite site,
      {required Widget drawn,
      required String label,
      required ThemeData theme}) {
    final id = site.model.siteId;
    final key = 'site:$id';
    final shown = _shown;
    int position(SiteId siteId) =>
        shown.indexWhere((s) => s.model.siteId == siteId);
    final at = position(id);
    final words = WidgetsLocalizations.of(context);

    return DragTarget<_DraggedSite>(
      onWillAcceptWithDetails: (d) => d.data.siteId != id,
      onMove: (_) => _hover(key),
      onLeave: (_) => _unhover(key),
      onAcceptWithDetails: (d) =>
          unawaited(_dropSite(d.data.siteId, ontoSiteId: id)),
      builder: (context, candidates, _) {
        final from = candidates.isEmpty ? null : candidates.first?.siteId;
        // The site lands in this one's place: above it coming from below,
        // below it coming from above.
        final above = from != null && position(from) > position(id);
        return LongPressDraggable<_DraggedSite>(
          data: _DraggedSite(id),
          hitTestBehavior: HitTestBehavior.opaque,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          onDragUpdate: (d) => _autoScrollAt(d.globalPosition),
          onDragEnd: (_) => _stopAutoScroll(),
          onDraggableCanceled: (_, _) => _stopAutoScroll(),
          feedback: _feedback(label, theme: theme),
          childWhenDragging:
              Opacity(opacity: TabRows.draggingOpacity, child: drawn),
          child: Semantics(
            customSemanticsActions: {
              if (at > 0)
                CustomSemanticsAction(label: words.reorderItemUp): () =>
                    unawaited(_dropSite(id,
                        ontoSiteId: shown[at - 1].model.siteId)),
              if (at >= 0 && at < shown.length - 1)
                CustomSemanticsAction(label: words.reorderItemDown): () =>
                    unawaited(_dropSite(id,
                        ontoSiteId: shown[at + 1].model.siteId)),
            },
            child: Stack(
              children: [
                drawn,
                if (from != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: above ? 0 : null,
                    bottom: above ? null : 0,
                    height: TabRows.dropLineWidth,
                    child: IgnorePointer(
                        child: ColoredBox(color: theme.colorScheme.accentIndicator)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A site's heading, or a one-tab site's row (TAB-021), as a place a tab
  /// of another site may land: as that site's last root, as past a tree's
  /// last row (LIR-025). A folded site shows only its heading.
  Widget _siteTabTarget(TabsSheetSite site,
          {required Widget drawn, required ThemeData theme}) =>
      DragTarget<_DraggedTab>(
        onWillAcceptWithDetails: (d) => !identical(d.data.site, site.model) &&
            _movesTo(d.data, into: site.model),
        onAcceptWithDetails: (d) =>
            _drop(d.data, into: site.model, drop: const TabDrop.toEnd()),
        builder: (context, candidates, _) => Stack(
          children: [
            drawn,
            if (candidates.isNotEmpty)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.accentIndicator
                          .withValues(alpha: 0.08),
                      border: Border.all(
                          color: theme.colorScheme.accentIndicator,
                          width: TabRows.dropLineWidth),
                      borderRadius: BorderRadius.circular(Radii.lg),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  /// Marks [key], and [zone] in it, as where the drag in progress would land.
  void _hover(String key, {TabDropZone? zone}) {
    if (_dropKey == key && _dropZone == zone) return;
    setState(() {
      _dropKey = key;
      _dropZone = zone;
    });
  }

  void _unhover(String key) {
    if (_dropKey == key) setState(() => _dropKey = _dropZone = null);
  }

  /// Closes the sheet, then hands [action] to the host. The sidebar and
  /// the drawer stay where they are: the host decides what a pick does.
  VoidCallback _closing(VoidCallback action) => () {
        if (!_docked) Navigator.of(context).pop();
        action();
      };

  /// Asks which of [hosts] the tab runs as, [current] marked, and runs it
  /// as the one picked.
  Future<void> _runAs(TabsSheetRunAs runAs,
      {required WebViewModel site,
      required TabId tabId,
      required List<WebViewModel> hosts,
      required WebViewModel current}) async {
    final loc = AppLocalizations.of(context);
    final picked = await showDialog<WebViewModel>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(loc.tabsRunAs),
        children: [
          for (final host in hosts)
            ListTile(
              leading: UnifiedFaviconImage.site(host, size: IconSizes.inline),
              title: Text(host.getDisplayName(),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: identical(host, current)
                  ? const Icon(Icons.check)
                  : ContainerMark(site: host),
              selected: identical(host, current),
              onTap: () => Navigator.pop(ctx, host),
            ),
        ],
      ),
    );
    if (picked == null || identical(picked, current) || !mounted) return;
    final listing = await runAs.run(site, tabId: tabId, host: picked);
    if (mounted) setState(() => _listing = listing);
  }

  /// Asks which of [sites] the tab and its subtree move to, and moves them
  /// there.
  Future<void> _moveTo(TabsSheetMoveTo moveTo,
      {required WebViewModel site,
      required TabId tabId,
      required List<WebViewModel> sites}) async {
    final loc = AppLocalizations.of(context);
    final picked = await showDialog<WebViewModel>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(loc.tabsMoveToSite),
        children: [
          for (final into in sites)
            ListTile(
              leading: UnifiedFaviconImage.site(into, size: IconSizes.inline),
              title: Text(into.getDisplayName(),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: ContainerMark(site: into),
              onTap: () => Navigator.pop(ctx, into),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final listing = await moveTo.run(site,
        tabId: tabId, into: picked, drop: const TabDrop.toEnd());
    if (mounted) setState(() => _listing = listing);
  }

  /// [close] of [tabId] in [site], with the sheet left up: its rows redraw
  /// from the listing the host hands back once the close has landed.
  Future<void> _close(TabsSheetClose close,
      {required WebViewModel site, required TabId tabId}) async {
    final (:listing, :kept) = await close(site, tabId: tabId);
    if (!mounted) return;
    setState(() => _listing = listing);
    if (kept != null && widget.onReopen != null) _offerUndo(kept);
  }

  /// The bar that takes [kept] back, in place of the scope switch until
  /// the offer ends or another close replaces it. The sheet draws it
  /// itself: a SnackBar shows only through a Scaffold, which here would
  /// take the taps meant for the rows beside it.
  void _offerUndo(ClosedTabs kept) {
    _undoEnds?.cancel();
    _undoEnds = MediaQuery.of(context).accessibleNavigation
        ? null
        : Timer(Motion.undoOffer, () {
            if (mounted) setState(() => _undo = null);
          });
    setState(() => _undo = kept);
  }

  Future<void> _takeBack(ClosedTabs kept) async {
    _undoEnds?.cancel();
    setState(() => _undo = null);
    final listing = await widget.onReopen!(kept);
    if (mounted) setState(() => _listing = listing);
  }

  Widget _undoBar(ClosedTabs kept,
      {required AppLocalizations loc, required ThemeData theme}) {
    final scheme = theme.colorScheme;
    final tab = kept.first;
    return Semantics(
      key: ObjectKey(kept),
      liveRegion: true,
      container: true,
      child: Material(
        color: scheme.inverseSurface,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
              Spacing.lg, Spacing.xs, Spacing.sm, Spacing.xs),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  loc.tabsClosedNamed(_titleOf(tab)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: scheme.onInverseSurface),
                ),
              ),
              TextButton(
                onPressed: () => unawaited(_takeBack(kept)),
                style: TextButton.styleFrom(
                    foregroundColor: scheme.inversePrimary),
                child: Text(loc.tabsUndoClose),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _dropSite(SiteId siteId, {required SiteId ontoSiteId}) async {
    _stopAutoScroll();
    setState(() => _dropKey = _dropZone = null);
    final moved = await widget.onMoveSite?.call(siteId, ontoSiteId: ontoSiteId);
    if (!mounted || moved == null) return;
    setState(() => _listing = (sites: moved, wayBack: _listing.wayBack));
  }

  List<Widget> _rowsFor(TabsSheetSite site,
      {required AppLocalizations loc, required ThemeData theme}) {
    final out = _rowsOf(site,
        rows: TabLifecycleEngine.treeOrder(site.model.tabs),
        loc: loc,
        theme: theme,
        drag: widget.onMoveTab == null ? _Drag.none : _Drag.lifts);
    if (widget.onMoveTab != null) out.add(_endTarget(site, theme: theme));
    return out;
  }

  List<Widget> _rowsOf(TabsSheetSite site, {required List<TabRow> rows,
      required AppLocalizations loc, required ThemeData theme,
     required _Drag drag}) {
    final hidden = <String>{};
    final out = <Widget>[];
    final shape = (
      drag: drag,
      gutter: _docked || rows.any((r) => r.childCount > 0),
      asSite: false,
    );
    for (final row in rows) {
      final parentId = row.tab.parentId;
      // A collapsed tab hides its whole subtree, so a descendant is hidden
      // when any ancestor is. A row at depth 0 is a root as shown, whatever
      // it hangs from in its own tree.
      final under = row.depth > 0 &&
          parentId != null &&
          (hidden.contains(parentId) ||
              _collapsed.contains(_keyOf(site, tabId: parentId)));
      if (under) hidden.add(row.tab.id);
      out.add(Fold(
        key: ValueKey(('tab row', site.model.siteId, row.tab.id)),
        open: !under,
        child: _row(site, row: row, loc: loc, theme: theme, shape: shape),
      ));
    }
    return out;
  }

  Widget _row(TabsSheetSite site,
      {required TabRow row,
      required AppLocalizations loc,
      required ThemeData theme,
      required _RowShape shape}) {
    final tab = row.tab;
    // A hosted tab runs as another site (LIR-018), a foreign one as its owner
    // in another site's domain (LIR-034): the row shows the site it runs as
    // and names it, since two rows with one URL can be two identities.
    final host = site.model.hostOf(tab);
    final identity = host ?? site.model;
    final domain = addressOf(tab.url, loc: loc);
    final name = site.model.getDisplayName();
    final pageTitle = _titleOf(tab);
    // A one-tab site's row names the site first, so its second line is the
    // page: the title, or the domain where the title only repeats the name.
    final page = !shape.asSite
        ? domain
        : tab.title?.isNotEmpty == true &&
                tab.title!.toLowerCase() != name.toLowerCase()
            ? tab.title!
            : domain;
    final runsAs = host == null && !site.model.isForeignTab(tab)
        ? page
        : '${loc.tabsRunsAs(identity.getDisplayName())} · $page';
    final secondLine =
        _listing.wayBack?.leadsBackTo(site.model.siteId, tabId: tab.id) ?? false
            ? '$runsAs · ${loc.tabsWhereYouWere}'
            : runsAs;
    final isActive = tab.id == site.model.activeTabId;
    // Loaded: the site's shown tab, or a warm one (TAB-011, TAB-023).
    final isLoaded = site.isLoaded &&
        (isActive || site.model.warmViews.containsKey(tab.id));
    final isOnScreen = isActive && isLoaded && site.isCurrent;
    final collapseKey = _keyOf(site, tabId: tab.id);
    final collapsed = _collapsed.contains(collapseKey);
    final corners = BorderRadius.circular(Radii.lg);
    Widget close(String tooltip,
            {required IconData icon, required TabsSheetClose onClose}) {
      final button = IconButton(
        iconSize: IconSizes.action,
        tooltip: tooltip,
        icon: Icon(icon),
        onPressed: () =>
            unawaited(_close(onClose, site: site.model, tabId: tab.id)),
      );
      final menu = widget.onSiteMenu;
      if (menu == null) return button;
      // The press that shows a tooltip elsewhere opens the site's menu here;
      // the tooltip still names the button to a screen reader.
      return Builder(
        builder: (context) => GestureDetector(
          onLongPressStart: (d) =>
              menu(context, site: site.model, position: d.globalPosition),
          onSecondaryTapDown: (d) =>
              menu(context, site: site.model, position: d.globalPosition),
          child: TooltipTheme(
            data: TooltipTheme.of(context)
                .copyWith(triggerMode: TooltipTriggerMode.manual),
            child: button,
          ),
        ),
      );
    }
    final rowBody = InkWell(
      onTap: _closing(() => widget.onOpenTab(site.model, tabId: tab.id)),
      borderRadius: corners,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: _rows.rowPadding),
        child: Row(
          children: [
            SizedBox(
                width: row.depth * _rows.indent +
                    (shape.gutter ? 0 : Spacing.sm)),
            if (shape.gutter) SizedBox(
              width: TapTargets.compact,
              height: TapTargets.compact,
              child: row.childCount == 0 || shape.asSite
                  ? const SizedBox.shrink()
                  : IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: IconSizes.inline,
                      tooltip:
                          collapsed ? loc.tabsExpand : loc.tabsCollapse,
                      icon: Icon(collapsed
                          ? Icons.chevron_right
                          : Icons.keyboard_arrow_down),
                      onPressed: () => setState(() {
                        if (!_collapsed.remove(collapseKey)) {
                          _collapsed.add(collapseKey);
                        }
                      }),
                    ),
            ),
            Expanded(
              // A stored tab is faded, as a browser fades an unloaded tab:
              // opening it reloads the page.
              child: Opacity(
                opacity: isLoaded ? 1 : TabRows.unloadedOpacity,
                child: Row(
                  children: [
                    ContainerMark(site: identity),
                    const SizedBox(width: Spacing.xs),
                    UnifiedFaviconImage.site(identity, size: IconSizes.inline),
                    const SizedBox(width: Spacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            shape.asSite ? name : pageTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: shape.asSite
                                ? theme.textTheme.bodyMedium
                                    ?.copyWith(fontWeight: FontWeight.w500)
                                : theme.textTheme.bodyMedium,
                          ),
                          Text(
                            // The whole subtree goes when a tab is collapsed,
                            // not just its direct children, so that is what
                            // the count says.
                            collapsed && row.childCount > 0
                                ? loc.tabsHiddenChildren(
                                    TabLifecycleEngine.descendants(
                                            site.model.tabs, id: tab.id)
                                        .length)
                                : secondLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Outside the fade: a site not loaded still holds its grants.
            if (shape.asSite) SiteRowBadges(site: site.model),
            if (site.tabsOn && row.childCount > 0)
              close(loc.tabsCloseSubtree, icon: Icons.layers_clear_outlined,
                  onClose: widget.onCloseSubtree),
            if (site.tabsOn)
              close(loc.tabsCloseTab, icon: Icons.close, onClose: widget.onCloseTab),
          ],
        ),
      ),
    );
    // The fade is the only visual cue, so a screen reader is told in words.
    final dragged = shape.drag == _Drag.lifts && widget.onMoveTab != null;
    final away = _toOtherSite(site, tab: tab);
    final drawn = Semantics(
      // A dragged row names its moves on the drag's node, this one with them.
      customSemanticsActions: dragged || away.isEmpty ? null : away,
      selected: isOnScreen,
      value: isLoaded ? (isOnScreen ? loc.tabsLive : loc.tabsLoaded) : null,
      child: isOnScreen
          ? Ink(
              decoration: BoxDecoration(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: corners,
              ),
              child: rowBody,
            )
          : rowBody,
    );
    if (widget.onMoveTab == null) return drawn;
    return switch (shape.drag) {
      _Drag.none => drawn,
      _Drag.lands =>
        _dragAndDrop(site, row: row, drawn: drawn, theme: theme, lifts: false),
      _Drag.lifts =>
        _dragAndDrop(site, row: row, drawn: drawn, theme: theme, lifts: true),
    };
  }

  String _keyOf(TabsSheetSite site, {required TabId tabId}) =>
      '${site.model.siteId}/$tabId';

  /// A long press lifts the row with its subtree; a drop in the top or
  /// bottom quarter of another row lands beside it, and in the middle, under
  /// it (TAB-015). A row that does not [lifts] only takes the drop.
  Widget _dragAndDrop(TabsSheetSite site,
      {required TabRow row,
      required Widget drawn,
      required ThemeData theme,
      required bool lifts}) {
    final tab = row.tab;
    final key = _keyOf(site, tabId: tab.id);
    final rowKey = _rowKeys.putIfAbsent(key, GlobalKey.new);
    final expanded = row.childCount > 0 && !_collapsed.contains(key);
    final dragged = _DraggedTab(site.model, tabId: tab.id, subtree: {
      tab.id,
      ...TabLifecycleEngine.descendants(site.model.tabs, id: tab.id)
          .map((t) => t.id),
    });

    TabDropZone zoneAt(Offset global) {
      final box = rowKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return TabDropZone.into;
      final y = box.globalToLocal(global).dy / box.size.height;
      if (y < 0.25) return TabDropZone.before;
      if (y > 0.75) return TabDropZone.after;
      return TabDropZone.into;
    }

    bool accepts(_DraggedTab d) => identical(d.site, site.model)
        ? !d.subtree.contains(tab.id)
        : _movesTo(d, into: site.model);

    return DragTarget<_DraggedTab>(
      onWillAcceptWithDetails: (d) => accepts(d.data),
      onMove: (d) {
        if (accepts(d.data)) _hover(key, zone: zoneAt(d.offset));
      },
      onLeave: (_) => _unhover(key),
      onAcceptWithDetails: (d) {
        final zone = zoneAt(d.offset);
        _drop(d.data,
            into: site.model,
            drop: TabDrop.onto(tab.id, zone: zone, targetExpanded: expanded),
            expand: zone == TabDropZone.into ? key : null);
      },
      builder: (context, candidates, _) {
        final zone = candidates.isNotEmpty && _dropKey == key ? _dropZone : null;
        final indent = (row.depth +
                (zone == TabDropZone.after && expanded ? 1 : 0)) *
            _rows.indent;
        final line = theme.colorScheme.accentIndicator;
        final landing = Stack(
          key: rowKey,
          children: [
            drawn,
            if (zone == TabDropZone.into)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: line.withValues(alpha: 0.08),
                      border: Border.all(
                          color: line, width: TabRows.dropLineWidth),
                      borderRadius: BorderRadius.circular(Radii.lg),
                    ),
                  ),
                ),
              ),
            if (zone == TabDropZone.before || zone == TabDropZone.after)
              PositionedDirectional(
                start: indent,
                end: 0,
                top: zone == TabDropZone.before ? 0 : null,
                bottom: zone == TabDropZone.after ? 0 : null,
                height: TabRows.dropLineWidth,
                child: IgnorePointer(child: ColoredBox(color: line)),
              ),
          ],
        );
        if (!lifts) return landing;
        return LongPressDraggable<_DraggedTab>(
          data: dragged,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          onDragUpdate: (d) => _autoScrollAt(d.globalPosition),
          onDragEnd: (_) => _stopAutoScroll(),
          onDraggableCanceled: (_, _) => _stopAutoScroll(),
          feedback: _feedback(_titleOf(tab), theme: theme),
          childWhenDragging:
              Opacity(opacity: TabRows.draggingOpacity, child: drawn),
          child: Semantics(
            customSemanticsActions: {
              ..._tabMoves(site, row: row, dragged: dragged),
              ..._toOtherSite(site, tab: row.tab),
            },
            child: landing,
          ),
        );
      },
    );
  }

  /// The drops a drag of [row] can make, as a screen reader's actions on
  /// it: before the tab above it at its level, after the one below, under
  /// the one above, out of the tab it hangs from, or past the last row.
  /// A screen reader's way to move a tab and its subtree to another site,
  /// which a drag onto that site's tree makes (LIR-025).
  /// A screen reader's way to the moves a row has no button for: to another
  /// site (LIR-025), or running as one (LIR-027).
  Map<CustomSemanticsAction, VoidCallback> _toOtherSite(TabsSheetSite site,
      {required SiteTab tab}) {
    if (!site.tabsOn) return const {};
    final loc = AppLocalizations.of(context);
    return {
      if (widget.moveTo case final moveTo?)
        if (moveTo.sites(site.model, tabId: tab.id) case final sites
            when sites.isNotEmpty)
          CustomSemanticsAction(label: loc.tabsMoveToSite): () => unawaited(
              _moveTo(moveTo, site: site.model, tabId: tab.id, sites: sites)),
      if (widget.runAs case final runAs?)
        if (runAs.hosts(site.model, tabId: tab.id) case final hosts
            when hosts.isNotEmpty)
          CustomSemanticsAction(label: loc.tabsRunAs): () => unawaited(
              _runAs(runAs,
                  site: site.model,
                  tabId: tab.id,
                  hosts: hosts,
                  current: site.model.hostOf(tab) ?? site.model)),
    };
  }

  Map<CustomSemanticsAction, VoidCallback> _tabMoves(TabsSheetSite site,
      {required TabRow row, required _DraggedTab dragged}) {
    final loc = AppLocalizations.of(context);
    final words = WidgetsLocalizations.of(context);
    final rows = TabLifecycleEngine.treeOrder(site.model.tabs);
    final at = rows.indexWhere((r) => r.tab.id == row.tab.id);
    SiteTab? sibling({required int step}) {
      for (var i = at + step; i >= 0 && i < rows.length; i += step) {
        if (rows[i].depth < row.depth) return null;
        if (rows[i].depth == row.depth) return rows[i].tab;
      }
      return null;
    }

    final above = sibling(step: -1);
    final below = sibling(step: 1);
    final parent =
        site.model.tabs.where((t) => t.id == row.tab.parentId).firstOrNull;
    void drop(TabDrop to, {String? expand}) =>
        _drop(dragged, into: site.model, drop: to, expand: expand);
    return {
      if (above != null)
        CustomSemanticsAction(label: words.reorderItemUp): () =>
            drop(TabDrop.onto(above.id, zone: TabDropZone.before)),
      if (below != null)
        CustomSemanticsAction(label: words.reorderItemDown): () => drop(
            TabDrop.onto(below.id,
                zone: TabDropZone.after, targetExpanded: false)),
      if (above != null)
        CustomSemanticsAction(label: loc.tabsMoveUnder(_titleOf(above))): () =>
            drop(TabDrop.onto(above.id, zone: TabDropZone.into),
                expand: _keyOf(site, tabId: above.id)),
      if (parent != null)
        CustomSemanticsAction(label: loc.tabsMoveOutOf(_titleOf(parent))): () =>
            drop(TabDrop.onto(parent.id,
                zone: TabDropZone.after, targetExpanded: false)),
      if (row.depth > 0 || below != null)
        CustomSemanticsAction(label: words.reorderItemToEnd): () =>
            drop(const TabDrop.toEnd()),
    };
  }

  static String _titleOf(SiteTab tab) =>
      tab.title?.isNotEmpty == true ? tab.title! : tab.url;

  /// Past a site's last row: the dragged tab becomes its last root.
  Widget _endTarget(TabsSheetSite site, {required ThemeData theme}) {
    final key = 'end:${site.model.siteId}';
    return DragTarget<_DraggedTab>(
      onWillAcceptWithDetails: (d) => identical(d.data.site, site.model) ||
          _movesTo(d.data, into: site.model),
      onMove: (_) => _hover(key),
      onLeave: (_) => _unhover(key),
      onAcceptWithDetails: (d) =>
          _drop(d.data, into: site.model, drop: const TabDrop.toEnd()),
      builder: (context, candidates, _) => SizedBox(
        height: _rows.endTarget,
        child: candidates.isNotEmpty
            ? Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  height: TabRows.dropLineWidth,
                  width: double.infinity,
                  child: ColoredBox(color: theme.colorScheme.accentIndicator),
                ),
              )
            : null,
      ),
    );
  }

  /// Whether a drag of [d] may land in [into], another site's tree: where
  /// "Move to site..." would offer it (LIR-025).
  bool _movesTo(_DraggedTab d, {required WebViewModel into}) =>
      widget.moveTo?.sites(d.site, tabId: d.tabId).any((m) => identical(m, into)) ??
          false;

  /// [d] dropped in [into]'s tree: a move within its own tree (TAB-015), or
  /// a move to another site placed where it was dropped (LIR-025).
  void _drop(_DraggedTab d,
      {required WebViewModel into, required TabDrop drop, String? expand}) {
    _stopAutoScroll();
    if (!identical(d.site, into)) {
      setState(() => _dropKey = _dropZone = null);
      unawaited(_dropAcross(d, into: into, drop: drop, expand: expand));
      return;
    }
    final moved =
        widget.onMoveTab?.call(d.site, tabId: d.tabId, drop: drop) ??
            false;
    setState(() {
      _dropKey = _dropZone = null;
      if (moved && expand != null) _collapsed.remove(expand);
    });
  }

  Future<void> _dropAcross(_DraggedTab d,
      {required WebViewModel into,
      required TabDrop drop,
      required String? expand}) async {
    final moveTo = widget.moveTo;
    if (moveTo == null || !_movesTo(d, into: into)) return;
    final listing =
        await moveTo.run(d.site, tabId: d.tabId, into: into, drop: drop);
    if (!mounted) return;
    setState(() {
      _listing = listing;
      if (expand != null) _collapsed.remove(expand);
    });
  }

  Widget _feedback(String label, {required ThemeData theme}) =>
      Transform.translate(
        // Above and beside the finger, so the row it names stays readable.
        offset: const Offset(-Spacing.lg, -Spacing.xl * 2),
        child: Material(
          elevation: Elevations.floatingActive,
          borderRadius: BorderRadius.circular(Radii.lg),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.7,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: Spacing.md, vertical: Spacing.sm),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
        ),
      );

  /// Scroll the list while a drag holds near its top or bottom edge, so a tab
  /// can reach a row that is off screen.
  void _autoScrollAt(Offset global) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !_scroll.hasClients) return;
    final y = box.globalToLocal(global).dy;
    final step = y < TabRows.autoScrollEdge
        ? -TabRows.autoScrollStep
        : y > box.size.height - TabRows.autoScrollEdge
            ? TabRows.autoScrollStep
            : 0.0;
    if (step == 0) {
      _stopAutoScroll();
      return;
    }
    _autoScroll?.cancel();
    _autoScroll = Timer.periodic(Motion.autoScrollTick, (_) {
      if (!_scroll.hasClients) return _stopAutoScroll();
      final p = _scroll.position;
      final to = (p.pixels + step).clamp(p.minScrollExtent, p.maxScrollExtent);
      if (to == p.pixels) return _stopAutoScroll();
      _scroll.jumpTo(to);
    });
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
  }
}

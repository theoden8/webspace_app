import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/webspace_model.dart';

/// Pure logic for webspace selection and filtering, extracted from
/// `_WebSpacePageState` so the "which sites are visible / which loaded sites
/// should be disposed on a webspace switch" rules can be exercised headlessly.
///
/// No rendering dependencies: every method takes plain collections in and
/// returns plain collections out. `ConnectivityService` stays at the caller —
/// offline-vs-online is a policy decision the engine doesn't make.
class WebspaceSelectionEngine {
  /// Recomputes each webspace's runtime `siteIndices` from its persisted
  /// `siteIds` against [siteIdsByPosition], in `siteIds` order; ids with no
  /// position drop out of the projection. "All" is synthetic and skipped.
  static void resolveIndices(
    List<Webspace> webspaces, {
    required List<String> siteIdsByPosition,
  }) {
    final positionBySiteId = <String, int>{
      for (var i = 0; i < siteIdsByPosition.length; i++)
        siteIdsByPosition[i]: i,
    };
    for (final ws in webspaces) {
      if (ws.isAll) continue;
      ws.siteIndices = [
        for (final sid in ws.siteIds) ?positionBySiteId[sid],
      ];
    }
  }

  /// A launcher grid's drop of [id] onto the place [onto] holds, as the
  /// [reorder] it asks for: both read in [webspaces]; null where nothing
  /// moves, "All" or onto itself.
  static ({int from, int to})? gridDrop(
    List<Webspace> webspaces, {
    required WebspaceId id,
    required WebspaceId onto,
  }) {
    final from = webspaces.indexWhere((w) => w.id == id);
    final target = webspaces.indexWhere((w) => w.id == onto);
    if (from <= 0 || target <= 0 || from == target) return null;
    return (from: from, to: target > from ? target + 1 : target);
  }

  /// Moves the webspace at [from] to [to], as a `ReorderableListView`
  /// reports a drop: an index past the dragged item counts the item itself.
  /// "All" stays first, so a move from or to position 0 changes nothing.
  /// Returns whether anything moved.
  static bool reorder(
    List<Webspace> webspaces, {
    required int from,
    required int to,
  }) {
    if (from == 0 || to == 0) return false;
    webspaces.insert(to > from ? to - 1 : to, webspaces.removeAt(from));
    return true;
  }

  /// Puts [site] in exactly the named webspaces in [spaces]: appended to
  /// each it joins, removed from each it leaves, every other site's place
  /// kept. "All" is synthetic and skipped. Returns whether anything changed.
  static bool setSiteMembership(
    List<Webspace> webspaces, {
    required SiteId site,
    required Set<WebspaceId> spaces,
  }) {
    var changed = false;
    for (final ws in webspaces) {
      if (ws.isAll) continue;
      final wanted = spaces.contains(ws.id);
      if (ws.siteIds.contains(site) == wanted) continue;
      if (wanted) {
        ws.siteIds.add(site);
      } else {
        ws.siteIds.remove(site);
      }
      changed = true;
    }
    return changed;
  }

  /// Whether [webspace] lists [site]: All lists every site, none lists none.
  static bool holdsSite({
    required SiteId site,
    required WebspaceId? webspace,
    required List<Webspace> webspaces,
  }) =>
      webspace == WebspaceId.all ||
      webspaces.any((ws) => ws.id == webspace && ws.siteIds.contains(site));

  /// Where the list goes when [site] comes on screen other than from the
  /// list (WEBSPACE-021), or null to stay: a named webspace holding it
  /// stays; else the webspace it was last [openedFrom] while that holds it,
  /// All among them; else All stays, and any other gives way to the first
  /// named webspace holding it, else to All.
  static WebspaceId? followSite({
    required SiteId site,
    required WebspaceId? selected,
    required WebspaceId? openedFrom,
    required List<Webspace> webspaces,
  }) {
    bool holds(WebspaceId? id) =>
        holdsSite(site: site, webspace: id, webspaces: webspaces);
    if (selected != WebspaceId.all && selected != null && holds(selected)) {
      return null;
    }
    final target = holds(openedFrom)
        ? openedFrom!
        : selected == WebspaceId.all
        ? WebspaceId.all
        : webspaces
                  .where((ws) => !ws.isAll && ws.siteIds.contains(site))
                  .firstOrNull
                  ?.id ??
              WebspaceId.all;
    return target == selected ? null : target;
  }

  /// Where the list goes back to when the sidebar folds over [site] on
  /// screen (WEBSPACE-021), or null to stay: a selected webspace holding it
  /// stays; else the first of [recent], latest first, that holds it; else
  /// as [followSite] picks with none remembered.
  static WebspaceId? backToSite({
    required SiteId site,
    required WebspaceId? selected,
    required List<WebspaceId?> recent,
    required List<Webspace> webspaces,
  }) {
    bool holds(WebspaceId? id) =>
        holdsSite(site: site, webspace: id, webspaces: webspaces);
    if (holds(selected)) return null;
    return followSite(
      site: site,
      selected: selected,
      openedFrom: recent.where(holds).firstOrNull,
      webspaces: webspaces,
    );
  }

  /// The indices displayed for `selectedWebspaceId`:
  ///
  ///   * `null`                        → empty list (home screen shows nothing)
  ///   * [WebspaceId.all]              → every index `0..siteCount-1`
  ///   * any other webspace id         → that webspace's `siteIndices`,
  ///                                     filtered to in-bounds of `siteCount`
  ///                                     (order preserved)
  ///   * unknown id                    → empty list
  static List<int> filteredSiteIndices({
    required WebspaceId? selectedWebspaceId,
    required List<Webspace> webspaces,
    required int siteCount,
  }) {
    if (selectedWebspaceId == null) return const [];
    if (selectedWebspaceId == WebspaceId.all) {
      return List<int>.generate(siteCount, (i) => i);
    }
    for (final ws in webspaces) {
      if (ws.id != selectedWebspaceId) continue;
      return ws.siteIndices.where((i) => i >= 0 && i < siteCount).toList();
    }
    return const [];
  }

  /// Site indices that should reset to their `initUrl` when the user taps
  /// an Android home-shortcut for [launchedIndex]: every site flagged
  /// (predicate true) that shares at least one named webspace with the
  /// launched site. The launched site itself is included if it satisfies
  /// the predicate. The synthetic "All" webspace is ignored — it has no
  /// stored `siteIndices` so it never anchors the reset (a flagged site
  /// only living in "All" still resets via its own toJson trip).
  ///
  /// Pure: no `setState`, no controller calls, no IO. The caller maps
  /// the returned indices back to webview disposal + persistence.
  static Set<int> indicesToResetOnShortcutLaunch({
    required int launchedIndex,
    required List<Webspace> webspaces,
    required bool Function(int index) flag,
  }) {
    if (launchedIndex < 0) return const {};
    // Anchor on the launched site itself, then expand by any named
    // webspace it lives in. A site that only lives in the synthetic "All"
    // webspace still resets via its own flag — no sibling propagation.
    final candidates = <int>{launchedIndex};
    for (final ws in webspaces) {
      if (ws.isAll) continue;
      if (!ws.siteIndices.contains(launchedIndex)) continue;
      candidates.addAll(ws.siteIndices);
    }
    return {for (final i in candidates) if (flag(i)) i};
  }
}

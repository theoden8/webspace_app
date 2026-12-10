/// Pure-Dart logic engine for dispatching inbound share/open intents to a
/// site (LIR-002, LIR-009, LIR-010, LIR-011, LIR-012). Mirrors the engine
/// pattern in `cookie_isolation.dart` / `site_unload_engine.dart`:
/// the engine returns a [DispatchAction] describing what should happen,
/// and `_WebSpacePageState` performs the IO/UI side-effects. No Flutter,
/// no platform channels, no setState — fully testable with fakes.
library;

import 'package:webspace/services/link_routing_service.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/navigation_decision_engine.dart'
    show NavigationDecision;
import 'package:webspace/services/outbound_preference.dart';
import 'package:webspace/services/url_host.dart';

/// What the OS handed us. `webspace://open?url=...` URLs are unwrapped to
/// `InboundUrl` before dispatch; `text/html` shares (Android) and HTML
/// files dropped via the future iOS Share Extension arrive as
/// `InboundHtml`.
sealed class InboundPayload {
  const InboundPayload();
}

class InboundUrl extends InboundPayload {
  final Uri url;
  const InboundUrl(this.url);
}

class InboundHtml extends InboundPayload {
  /// Whole HTML document.
  final String content;

  /// Display name, derived from filename or `<title>`. Used as the new
  /// site's `name` and `pageTitle`.
  final String? suggestedTitle;

  /// Optional source URI (typically `file://` or `content://`) — purely
  /// informational; the engine never opens it.
  final String? sourceUri;

  const InboundHtml({
    required this.content,
    this.suggestedTitle,
    this.sourceUri,
  });
}

/// Where a URL opened in a chosen site came from. A share arrives from outside
/// the app, so it gets the LIR-011 reset and resumes the site's tab (TAB-004).
/// A search is the user typing inside the app (LIR-030), as they would into
/// the engine's own search box: no reset, and a new tab when tabs are on.
enum InboundOrigin { share, search }

/// Subset of [WebViewModel] the engine needs. Adapter lives at the call
/// site so the engine has zero dependency on Flutter.
abstract class DispatchableSite implements RoutableSite {
  bool get incognito;
  bool get alwaysOpenHome;

  /// `getNormalizedDomain(initUrl)` — used for the in-domain main-vs-
  /// nested split. Pre-computed by the adapter so the engine never
  /// imports the alias table.
  String get navigationDomain;
}

sealed class DispatchAction {
  const DispatchAction();
}

/// Inbound URL is malformed, non-http(s), or has an empty host. The view
/// surfaces a snackbar and otherwise no-ops.
class DispatchUnsupported extends DispatchAction {
  final String reason;
  const DispatchUnsupported(this.reason);
}

/// Activate [siteId] and load [url] into its main webview.
///
/// `disposeBeforeLoad`/`wipeContainer`/`clearInMemoryCookies` are non-
/// negotiable: when the engine emits them, the executor MUST honour them
/// before activating. They are how the engine enforces the
/// always-open-home / incognito reset (LIR-011) so an inbound share
/// can't be loaded into an existing webview that's mid-session — a
/// defence against IP / session leakage across share boundaries.
class DispatchOpenInMain extends DispatchAction {
  final SiteId siteId;
  final String url;
  final bool disposeBeforeLoad;
  final bool wipeContainer;
  final bool clearInMemoryCookies;

  /// Load [url] in a new tab of the site instead of its active one (LIR-030,
  /// TAB-005). Only a search sets it, and only while tabs are on.
  final bool newTab;

  const DispatchOpenInMain({
    required this.siteId,
    required this.url,
    required this.disposeBeforeLoad,
    required this.wipeContainer,
    required this.clearInMemoryCookies,
    this.newTab = false,
  });
}

/// Open [url] in a nested in-app webview carrying the chosen site's
/// privacy settings. Used for cross-domain shares (LIR-011) so a site's
/// main session is not clobbered, and for outbound routing (LIR-015).
class DispatchOpenNested extends DispatchAction {
  final SiteId siteId;
  final String url;

  /// The screen opens over a site the user is browsing (outbound routing),
  /// so the executor leaves the webspace alone rather than switching to one
  /// that shows [siteId].
  final bool sourceIsParent;

  const DispatchOpenNested({
    required this.siteId,
    required this.url,
    this.sourceIsParent = false,
  });
}

/// A link into one of the user's sites, where the site on screen has tabs:
/// open it as a child tab of the tab it came from, run as [siteId] (LIR-032).
class DispatchOpenInTab extends DispatchAction {
  final SiteId siteId;
  final String url;
  const DispatchOpenInTab({required this.siteId, required this.url});
}

/// Outbound routing named no destination for a `blockOpenNested` decision:
/// open the nested screen with the source's own posture, as without routing.
class DispatchNestedFallback extends DispatchAction {
  const DispatchNestedFallback();
}

/// Create a brand-new site rooted at [home] (the stripped path) with
/// [initialClaims], then navigate the new webview to [fullUrl] (which
/// may equal [home]) on first activation.
class DispatchCreateSite extends DispatchAction {
  final String home;
  final String fullUrl;
  final List<DomainClaim> initialClaims;
  const DispatchCreateSite({
    required this.home,
    required this.fullUrl,
    required this.initialClaims,
  });
}

/// Create a brand-new site whose `initialHtml` is [html]. There is no
/// remote URL — the file lives in `HtmlImportStorage`. Naming hints from
/// [InboundHtml.suggestedTitle].
class DispatchCreateSiteFromHtml extends DispatchAction {
  final String html;
  final String? suggestedTitle;
  const DispatchCreateSiteFromHtml({
    required this.html,
    this.suggestedTitle,
  });
}

/// Surface the LIR-010 picker. The view owns the UI, including the
/// secondary site picker for the bind option. Once the user picks, call
/// back into `LinkIntentDispatchEngine.openInChosen`,
/// `bindToSite`, or `createNew` to get the follow-up action.
class DispatchShowPicker extends DispatchAction {
  final List<SiteId> winnerSiteIds;
  final bool offerBind;
  final bool offerCreate;

  /// Set for an outbound picker (LIR-016): the site whose link is being
  /// routed. It gets the remember checkbox and an "Open without routing" row,
  /// which nests the link with the source's own posture.
  final String? source;

  /// The pick opens a tab run as the chosen site rather than a nested screen
  /// (LIR-032). Only set with [source].
  final bool asTab;

  const DispatchShowPicker({
    required this.winnerSiteIds,
    required this.offerBind,
    required this.offerCreate,
    this.source,
    this.asTab = false,
  });
}

/// Pre-append [claimAdditions] to the chosen site (deduped) and persist;
/// then run [followUp]. Distilled into one action so the executor never
/// computes "what comes after binding" on its own — that decision is
/// fully owned by the engine.
class DispatchBindAndOpen extends DispatchAction {
  final SiteId chosenSiteId;
  final List<DomainClaim> claimAdditions;
  final DispatchAction followUp;
  const DispatchBindAndOpen({
    required this.chosenSiteId,
    required this.claimAdditions,
    required this.followUp,
  });
}

class LinkIntentDispatchEngine {
  LinkIntentDispatchEngine._();

  /// Initial dispatch on payload arrival. Returns the action the view
  /// should execute. For an HTML file payload there is no router stage —
  /// the only sensible operation is "create a new site for this file"
  /// (LIR-012); existing sites can't claim opaque file content.
  static DispatchAction dispatch({
    required InboundPayload payload,
    required List<DispatchableSite> sites,
  }) {
    if (payload is InboundHtml) {
      if (payload.content.isEmpty) {
        return const DispatchUnsupported('empty HTML payload');
      }
      return DispatchCreateSiteFromHtml(
        html: payload.content,
        suggestedTitle: payload.suggestedTitle,
      );
    }
    final url = (payload as InboundUrl).url;
    final target = _normalizeInbound(url);
    if (target == null) {
      return const DispatchUnsupported('non-http(s) target or empty host');
    }
    final match = LinkRoutingService.resolve(target, sites: sites);
    if (match is RoutingSingle) {
      return _openInExisting(match.site as DispatchableSite,
          inbound: target, origin: InboundOrigin.share, tabsEnabled: false);
    }
    return DispatchShowPicker(
      winnerSiteIds: match is RoutingAmbiguous
          ? match.sites
              .map((s) => s.siteId)
              .toList(growable: false)
          : const [],
      offerBind: sites.isNotEmpty,
      offerCreate: LinkRoutingService.strippedHomeUrl(target) != null,
    );
  }

  /// Whether routing takes a link [source]'s own webview is about to launch
  /// under [decision] (LIR-014). Null means it does not, and the webview's
  /// own launch runs: routing is off for the source (it is an option of the
  /// in-app external-link mode only), the kiosk shell is locked (KIOSK-002),
  /// the decision is not a nested launch, or [dispatchOutbound] names no
  /// destination. [candidates] is read only once the cheap gates pass.
  static DispatchAction? routeOutbound({
    required String url,
    required NavigationDecision decision,
    required bool routeOutboundLinks,
    required bool kioskLocked,
    required bool hadGesture,
    required bool containersActive,
    required DispatchableSite source,
    required List<OutboundPreference> sourcePrefs,
    required List<DispatchableSite> Function() candidates,
  }) {
    if (!routeOutboundLinks || kioskLocked) return null;
    if (decision != NavigationDecision.blockOpenNested) return null;
    final target = Uri.tryParse(url);
    if (target == null) return null;
    final action = dispatchOutbound(
      targetUrl: target,
      source: source,
      sourcePrefs: sourcePrefs,
      candidates: candidates(),
      hadGesture: hadGesture,
      containersActive: containersActive,
    );
    return action is DispatchNestedFallback ? null : action;
  }

  /// A link [source] would nest, where the owner has tabs: when one of the
  /// user's sites can run it as a tab ([hosts], already limited to the sites
  /// that may host in the owner's tree), it opens as a tab instead of a
  /// nested screen (LIR-032). [routeOutboundLinks] is the source's routing switch,
  /// and it decides the container (LIR-034): on, the tab runs as the site the
  /// link leads to, asking when several can; off, as [source] itself, anchored
  /// in the link's domain. Null keeps today's path. [urlNavigationDomain] is
  /// the link's `getNormalizedDomain`, which a host's navigation domain must
  /// equal.
  static DispatchAction? routeToTab({
    required Uri url,
    required String urlNavigationDomain,
    required bool tabsEnabled,
    required bool routeOutboundLinks,
    required bool containersActive,
    required bool kioskLocked,
    required bool hadGesture,
    required DispatchableSite source,
    required List<OutboundPreference> sourcePrefs,
    required List<DispatchableSite> Function() hosts,
  }) {
    if (!tabsEnabled || !containersActive || kioskLocked || !hadGesture) {
      return null;
    }
    if (url.scheme != 'http' && url.scheme != 'https' || url.host.isEmpty) {
      return null;
    }
    final able = _tabHosts(urlNavigationDomain,
        sourceSiteId: source.siteId, hosts: hosts());
    if (able.isEmpty) return null;
    if (!routeOutboundLinks) {
      return DispatchOpenInTab(siteId: source.siteId, url: url.toString());
    }
    final sites = _tabHostChoice(url,
        sourceSiteId: source.siteId, sourcePrefs: sourcePrefs, able: able);
    return sites.length == 1
        ? DispatchOpenInTab(siteId: sites.single.siteId, url: url.toString())
        : DispatchShowPicker(
            winnerSiteIds: [for (final s in sites) s.siteId],
            offerBind: false,
            offerCreate: false,
            source: source.siteId,
            asTab: true,
          );
  }

  /// The sites a long-pressed link may open as, in a new tab of the owner's
  /// tree, one menu row each (LIR-020): every one of [hosts] (already the
  /// sites that may host there) whose navigation domain is the link's, less
  /// [source], the identity the tab on screen runs as. The order is LIR-014's:
  /// the sites [source]'s preferences or the most specific claims pick, then
  /// the rest as [hosts] lists them. The routing switch decides none of it,
  /// since each row names the site it opens as.
  static List<SiteId> newTabHosts({
    required Uri url,
    required String urlNavigationDomain,
    required DispatchableSite source,
    required List<OutboundPreference> sourcePrefs,
    required List<DispatchableSite> hosts,
  }) {
    if (url.scheme != 'http' && url.scheme != 'https' || url.host.isEmpty) {
      return const [];
    }
    final able = _tabHosts(urlNavigationDomain,
        sourceSiteId: source.siteId, hosts: hosts);
    if (able.isEmpty) return const [];
    final first = [
      for (final s in _tabHostChoice(url,
          sourceSiteId: source.siteId, sourcePrefs: sourcePrefs, able: able))
        s.siteId,
    ];
    return [
      ...first,
      for (final s in able)
        if (!first.contains(s.siteId)) s.siteId,
    ];
  }

  /// The sites a tab of [owner]'s tree may run as (LIR-027): [owner] when the
  /// page is inside its navigation domain, then every one of [hosts]
  /// (already the sites that may host there) whose navigation domain is the
  /// page's, in [hosts]'s order.
  static List<SiteId> runAsHosts({
    required String urlNavigationDomain,
    required DispatchableSite owner,
    required List<DispatchableSite> hosts,
  }) =>
      [
        if (owner.navigationDomain == urlNavigationDomain) owner.siteId,
        ..._tabHosts(urlNavigationDomain,
                sourceSiteId: owner.siteId, hosts: hosts)
            .map((h) => h.siteId),
      ];

  /// The sites a nested screen's page may be kept as a tab as (LIR-021):
  /// the [screen]'s own site where it may run the page in the owner's tree
  /// ([screenMayHost], and the page in its navigation domain), else the
  /// sites [newTabHosts] lists for the page, with [screen] as the source.
  static KeepAsTabHosts keepAsTabHosts({
    required Uri url,
    required String urlNavigationDomain,
    required DispatchableSite screen,
    required bool screenMayHost,
    required List<OutboundPreference> screenPrefs,
    required List<DispatchableSite> hosts,
  }) {
    if (url.scheme != 'http' && url.scheme != 'https' || url.host.isEmpty) {
      return const KeepAsOneOf([]);
    }
    if (screenMayHost && screen.navigationDomain == urlNavigationDomain) {
      return KeepAsItsSite(screen.siteId);
    }
    return KeepAsOneOf(newTabHosts(
      url: url,
      urlNavigationDomain: urlNavigationDomain,
      source: screen,
      sourcePrefs: screenPrefs,
      hosts: hosts,
    ));
  }

  /// The site a tab opened from a link runs as now (LIR-034), for a tab whose
  /// [opener]'s routing switch may have changed since: the site [routeToTab]
  /// would open its [homeUrl] as. With routing off, or with no site of the
  /// user's left that can run the link, that is the opener. When several
  /// sites can, [current] is kept if it is one of them, since the user picked
  /// it, else the tab stays with the opener rather than being put in one of
  /// them silently.
  static SiteId linkTabRunsAs({
    required Uri homeUrl,
    required String homeNavigationDomain,
    required bool routeOutboundLinks,
    required bool containersActive,
    required DispatchableSite opener,
    required List<OutboundPreference> openerPrefs,
    required List<DispatchableSite> Function() hosts,
    required SiteId current,
  }) {
    if (!routeOutboundLinks || !containersActive) return opener.siteId;
    final able = _tabHosts(homeNavigationDomain,
        sourceSiteId: opener.siteId, hosts: hosts());
    if (able.isEmpty) return opener.siteId;
    final sites = _tabHostChoice(homeUrl,
        sourceSiteId: opener.siteId, sourcePrefs: openerPrefs, able: able);
    if (sites.length == 1) return sites.single.siteId;
    return sites.any((s) => s.siteId == current) ? current : opener.siteId;
  }

  static List<DispatchableSite> _tabHosts(
    String navigationDomain, {
    required SiteId sourceSiteId,
    required List<DispatchableSite> hosts,
  }) =>
      [
        for (final h in hosts)
          if (h.siteId != sourceSiteId && h.navigationDomain == navigationDomain)
            h,
      ];

  /// The sites a link is for, chosen as LIR-014 chooses: the source's
  /// preferences first, then claim specificity. More than one means ask.
  static List<RoutableSite> _tabHostChoice(
    Uri url, {
    required SiteId sourceSiteId,
    required List<OutboundPreference> sourcePrefs,
    required List<DispatchableSite> able,
  }) {
    final resolution = LinkRoutingService.resolveOutbound(url,
        sourceSiteId: sourceSiteId, sourcePrefs: sourcePrefs, candidates: able);
    return switch (resolution) {
      OutboundByPreference(:final site) ||
      OutboundByClaims(match: RoutingSingle(:final site)) =>
        [site],
      OutboundByClaims(match: RoutingAmbiguous(:final sites)) => sites,
      // A host with claims of its own that leave this host out still runs
      // its navigation domain.
      OutboundByClaims(match: RoutingNone()) || OutboundSelfMatch() => able,
    };
  }

  /// A link the source site opens, which the navigation engine decided to
  /// nest (LIR-014, LIR-015). The caller has already checked
  /// `routeOutboundLinks`. Routing needs a gesture and the container engine;
  /// without either, or when nothing but the source claims the link, the
  /// link nests with the source's own posture.
  static DispatchAction dispatchOutbound({
    required Uri targetUrl,
    required DispatchableSite source,
    required List<OutboundPreference> sourcePrefs,
    required List<DispatchableSite> candidates,
    required bool hadGesture,
    required bool containersActive,
  }) {
    const unrouted = DispatchNestedFallback();
    if (!hadGesture || !containersActive) return unrouted;
    final resolution = LinkRoutingService.resolveOutbound(
      targetUrl,
      sourceSiteId: source.siteId,
      sourcePrefs: sourcePrefs,
      candidates: candidates,
    );
    switch (resolution) {
      case OutboundByPreference(:final site):
      case OutboundByClaims(match: RoutingSingle(:final site)):
        return openOutbound(url: targetUrl, site: site);
      case OutboundByClaims(match: RoutingAmbiguous(:final sites)):
        return DispatchShowPicker(
          winnerSiteIds:
              sites.map((s) => s.siteId).toList(growable: false),
          offerBind: false,
          offerCreate: false,
          source: source.siteId,
        );
      case OutboundByClaims(match: RoutingNone()):
      case OutboundSelfMatch():
        return unrouted;
    }
  }

  /// A routed outbound link, or the user's pick from the outbound picker: a
  /// nested screen with [site]'s posture over the source, never a webspace
  /// switch and never the destination's main webview (LIR-015).
  static DispatchOpenNested openOutbound({
    required Uri url,
    required RoutableSite site,
  }) =>
      DispatchOpenNested(
        siteId: site.siteId,
        url: url.toString(),
        sourceIsParent: true,
      );

  /// The user picked [site] in the outbound picker (LIR-016): the routed
  /// open, and with [remember] the source's preference list grown by
  /// [preferencesToRemember]. `preferences` is null when the list does not
  /// change, so the caller persists only on a change.
  static ({List<OutboundPreference>? preferences, DispatchOpenNested action})
      pickOutbound({
    required Uri url,
    required RoutableSite site,
    required bool remember,
    required List<OutboundPreference> existing,
  }) {
    final additions = remember
        ? preferencesToRemember(
            url: url,
            targetSiteId: site.siteId,
            existing: existing,
          )
        : const <OutboundPreference>[];
    return (
      preferences: additions.isEmpty ? null : [...existing, ...additions],
      action: openOutbound(url: url, site: site),
    );
  }

  /// The preferences a remembered outbound pick adds to the source
  /// (LIR-016): one per claim of [url] the source does not hold yet, whatever
  /// that claim's current target.
  static List<OutboundPreference> preferencesToRemember({
    required Uri url,
    required SiteId targetSiteId,
    required List<OutboundPreference> existing,
  }) {
    final held = {for (final p in existing) p.claim};
    return [
      for (final claim in LinkRoutingService.claimsToAdoptUrl(url))
        if (held.add(claim))
          OutboundPreference(claim: claim, targetSiteId: targetSiteId),
    ];
  }

  /// User picked an "Open in [site]" row from the picker, or web search runs
  /// in [site] (LIR-030, [InboundOrigin.search]).
  static DispatchAction openInChosen({
    required Uri inbound,
    required DispatchableSite site,
    InboundOrigin origin = InboundOrigin.share,
    bool tabsEnabled = false,
  }) {
    final target = _normalizeInbound(inbound) ?? inbound;
    return _openInExisting(site,
        inbound: target, origin: origin, tabsEnabled: tabsEnabled);
  }

  /// User picked "Send [host] (and subdomains) to [site]". The returned
  /// [DispatchBindAndOpen] tells the executor to mutate the site's
  /// claim list and then proceed with the same in-domain decision.
  static DispatchAction bindToSite({
    required Uri inbound,
    required DispatchableSite site,
  }) {
    final target = _normalizeInbound(inbound) ?? inbound;
    final additions = LinkRoutingService.claimsToAdoptUrl(target);
    return DispatchBindAndOpen(
      chosenSiteId: site.siteId,
      claimAdditions: additions,
      // Even after binding, the in-domain check is keyed off
      // `navigationDomain` (= getNormalizedDomain(initUrl)), which is
      // unchanged. So a bind from f-droid.org to a duckduckgo.com site
      // still produces an out-of-domain share → nested webview. This is
      // by design (LIR-011): claims drive routing of *future* arrivals;
      // the current arrival respects the existing site's session.
      followUp: _openInExisting(site,
          inbound: target, origin: InboundOrigin.share, tabsEnabled: false),
    );
  }

  /// User picked a site from the "send / open to a site" list (LIR-010
  /// option 2). When [claimDomain] is true the chosen site adopts the URL's
  /// host as a claim before opening ([bindToSite]); when false (the default
  /// per discussion #439) the URL just opens in the chosen site and no claim
  /// is persisted ([openInChosen]). The opt-in is surfaced as the global
  /// `linkHandlingClaimDomains` setting.
  static DispatchAction sendToSite({
    required Uri inbound,
    required DispatchableSite site,
    required bool claimDomain,
  }) =>
      claimDomain
          ? bindToSite(inbound: inbound, site: site)
          : openInChosen(inbound: inbound, site: site);

  /// User picked "Create new site for [host]".
  static DispatchAction createNew({required Uri inbound}) {
    final target = _normalizeInbound(inbound) ?? inbound;
    final home = LinkRoutingService.strippedHomeUrl(target);
    if (home == null) {
      return const DispatchUnsupported('cannot strip path for create');
    }
    final claims = target.hasPort
        ? LinkRoutingService.claimsToAdoptUrl(target)
        : () {
            final base = getBaseDomain(target.host);
            return base.isEmpty
                ? const <DomainClaim>[]
                : [DomainClaim.baseDomain(base)];
          }();
    return DispatchCreateSite(
      home: home,
      fullUrl: target.toString(),
      initialClaims: claims,
    );
  }

  static DispatchAction _openInExisting(
    DispatchableSite site, {
    required Uri inbound,
    required InboundOrigin origin,
    required bool tabsEnabled,
  }) {
    final inDomain =
        getNormalizedDomain(inbound.toString()) == site.navigationDomain;
    if (!inDomain) {
      return DispatchOpenNested(
        siteId: site.siteId,
        url: inbound.toString(),
      );
    }
    if (origin == InboundOrigin.search) {
      return DispatchOpenInMain(
        siteId: site.siteId,
        url: inbound.toString(),
        disposeBeforeLoad: false,
        wipeContainer: false,
        clearInMemoryCookies: false,
        newTab: tabsEnabled,
      );
    }
    final reset = site.incognito || site.alwaysOpenHome;
    return DispatchOpenInMain(
      siteId: site.siteId,
      url: inbound.toString(),
      disposeBeforeLoad: reset,
      wipeContainer: site.incognito,
      clearInMemoryCookies: site.incognito,
    );
  }

  static Uri? _normalizeInbound(Uri raw) {
    final unwrapped = raw.scheme.toLowerCase() == 'webspace'
        ? LinkRoutingService.parseWebspaceUri(raw)
        : raw;
    if (unwrapped == null) return null;
    if (unwrapped.scheme != 'http' && unwrapped.scheme != 'https') {
      return null;
    }
    if (unwrapped.host.isEmpty) return null;
    return unwrapped;
  }
}

/// Where a nested screen's page may be kept as a tab (LIR-021).
sealed class KeepAsTabHosts {
  const KeepAsTabHosts();
}

/// As the site the screen runs as.
final class KeepAsItsSite extends KeepAsTabHosts {
  const KeepAsItsSite(this.site);
  final SiteId site;
}

/// As one of [sites], each its own menu row; none when [sites] is empty.
final class KeepAsOneOf extends KeepAsTabHosts {
  const KeepAsOneOf(this.sites);
  final List<SiteId> sites;
}

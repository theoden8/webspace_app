/// A tab of one site.
///
/// Spec: `openspec/changes/inactive-tabs/specs/inactive-tabs/spec.md`
/// (TAB-001..TAB-003), and LIR-018 for hosted tabs.
///
/// A tab renders inside the container and posture of the site it runs as: its
/// owner, or the site named by [SiteTab.hostSiteId]. Its [url] stays inside
/// that site's domain, except for a tab a link opened while its opener's
/// routing was off (LIR-034), which stays inside the link's domain. Either
/// way "which container does this tab use" has exactly one answer, the site
/// it runs as. A site holds one live webview,
/// bound to its active tab; every other tab is parked — this record in
/// SharedPreferences plus, when it has a back/forward stack worth keeping, one
/// encrypted file under the key [webViewStateKey] names. No renderer, no
/// native object.
library;

import 'dart:collection';
import 'dart:math';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/utils/epoch_millis.dart';

/// A tab id is concatenated into a state-storage file name, so it takes the
/// same path-safe shape as a siteId — minus `.`, which separates the two
/// halves of a state key.
final RegExp _kTabIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

/// A tab's identity within its site's list. Made by [TabId.mint] for a new
/// tab, [TabId.parse] for one read from outside, or [TabId.new] for one
/// already in hand; never a bare [String].
extension type const TabId._(String raw) implements String {
  /// A tab id the app made or handed out before.
  factory TabId(String raw) {
    assert(_kTabIdPattern.hasMatch(raw), 'a tab id is path-safe: $raw');
    return TabId._(raw);
  }

  /// A fresh id for a new tab.
  factory TabId.mint() {
    final now = DateTime.now().microsecondsSinceEpoch;
    final random = Random().nextInt(999999);
    return TabId('t${now.toRadixString(36)}-${random.toRadixString(36)}');
  }

  /// [raw] when it is a path-safe token; null otherwise.
  static TabId? parse(Object? raw) =>
      raw is String && _kTabIdPattern.hasMatch(raw) ? TabId._(raw) : null;
}

/// Id of the tab a site starts with, and of the one synthesised when legacy
/// JSON (no `tabs` key) is rehydrated.
///
/// Fixed rather than generated so the single-tab case round-trips: its
/// navigation-state file keeps the same name across restarts even though
/// serialisation omits the tab list entirely.
const TabId kPrimaryTabId = TabId._('main');

/// Storage key for one tab's `controller.saveState()` bytes.
///
/// `.` is the separator because neither half can contain one: both are
/// `[A-Za-z0-9_-]`. That keeps `<siteId>.` a sound prefix for "every state
/// file this site owns", which is what site deletion and archive close sweep
/// on.
String webViewStateKey(SiteId siteId, {required TabId tabId}) =>
    '$siteId.$tabId';

/// The site each tab of [site] runs as, the model's `host[s]`, read for any
/// tab as the model reads `host[s][t]`: [site] itself for a tab the list
/// does not hold.
final class TabHosts<S> extends MapView<TabId, S> {
  TabHosts(super.map, {required this.site});

  final S site;

  @override
  S operator [](Object? key) => super[key] ?? site;
}

/// Where a load of a site's home page in a tab ended up after its redirects
/// (TAB-014): [url], loaded from [home], the site's home address then. A login
/// page that forwards to the dashboard lands on the dashboard, and a tab
/// there is still at home.
typedef HomeArrival = ({String home, String url});

class SiteTab {
  SiteTab({
    TabId? id,
    required this.url,
    this.title,
    this.parentId,
    SiteId? hostSiteId,
    SiteId? openerSiteId,
    this.homeUrl,
    this.homeArrival,
    DateTime? createdAt,
    DateTime? lastActiveAt,
  })  : _hostSiteId = hostSiteId,
        _openerSiteId = openerSiteId,
        id = id ?? TabId.mint(),
        createdAt = createdAt ?? DateTime.now(),
        lastActiveAt = lastActiveAt ?? createdAt ?? DateTime.now();

  /// The tab a site starts with. See [kPrimaryTabId].
  SiteTab.primary({required String url, String? title})
      : this(id: kPrimaryTabId, url: url, title: title);

  final TabId id;
  String url;
  String? title;

  /// The tab this one was opened from, or null for a root tab. Always another
  /// tab of the same site's list, though it may run in another container.
  TabId? parentId;

  /// The site this tab runs as when it is not its owner (LIR-018): its
  /// container, posture and navigation rules. Null means the owner. The owner
  /// normalises its own id to null, so a value always names another site.
  /// The model's `host`, written only through [hostCell].
  SiteId? get hostSiteId => _hostSiteId;
  SiteId? _hostSiteId;

  /// A host naming [owner] is none: the owner normalises its own id to null
  /// as it is built, before any runtime holds it.
  void ownedBy(SiteId owner) {
    if (_hostSiteId == owner) _hostSiteId = null;
  }

  static final hostCell = SharedAt<SiteTab, SiteId?>(
    ModelVar.host,
    read: (t) => t._hostSiteId,
    write: (t, {required to}) => t._hostSiteId = to,
  );

  /// The site whose page opened this tab from a link into one of the user's
  /// sites (LIR-034), or null for a tab nothing routes: one the user opened
  /// by hand, a search's results, a link inside the page's own domain. Its
  /// routing switch decides the container: on, the tab runs as the site the
  /// link leads to; off, as the opener. May name the owner. With [homeUrl],
  /// the model's `opener`, written only through [openerCell].
  SiteId? get openerSiteId => _openerSiteId;
  SiteId? _openerSiteId;

  static final openerCell = SharedAt<SiteTab, SiteId?>(
    ModelVar.opener,
    read: (t) => t._openerSiteId,
    write: (t, {required to}) => t._openerSiteId = to,
  );

  /// The link such a tab was opened at. The tab navigates inside this URL's
  /// domain whatever it runs as, which is what lets a flip of the opener's
  /// switch move it between containers without moving it between domains.
  final String? homeUrl;

  /// Where this tab's last fresh load of the site's home page arrived, when a
  /// redirect took it elsewhere; null when it never loaded home or home
  /// stayed put. Written as that first page loads, not on later moves, so
  /// leaving the page by a link does not move it.
  HomeArrival? homeArrival;

  /// Whether this is the one tab a site that never opened a second carries,
  /// as the JSON read synthesises it when the site saved no tab list.
  bool get isSynthesisedPrimary =>
      id == kPrimaryTabId && parentId == null && homeArrival == null;

  /// Whether the opener's routing switch decides this tab's container.
  bool get followsOpener => openerSiteId != null && homeUrl != null;

  final DateTime createdAt;
  DateTime lastActiveAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        if (title != null) 'title': title,
        if (parentId != null) 'parentId': parentId,
        if (hostSiteId != null) 'hostSiteId': hostSiteId,
        if (openerSiteId != null) 'openerSiteId': openerSiteId,
        if (homeUrl != null) 'homeUrl': homeUrl,
        if (homeArrival case (:final home, :final url))
          'homeArrival': {'home': home, 'url': url},
        'createdAt': createdAt.millisecondsSinceEpoch,
        'lastActiveAt': lastActiveAt.millisecondsSinceEpoch,
      };

  /// Null for a record that cannot name a tab: no usable id, or no url. A
  /// partial write or a hand-edited backup drops that entry rather than
  /// sinking the whole site.
  static SiteTab? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<dynamic, dynamic>();
    final id = TabId.parse(json['id']);
    final url = json['url'];
    if (id == null || url is! String || url.isEmpty) return null;
    return SiteTab(
      id: id,
      url: url,
      title: json['title'] is String ? json['title'] as String : null,
      parentId: TabId.parse(json['parentId']),
      hostSiteId: SiteId.parse(json['hostSiteId']),
      openerSiteId: SiteId.parse(json['openerSiteId']),
      homeUrl: _webUrl(json['homeUrl']),
      homeArrival: switch (json['homeArrival']) {
        {'home': final String home, 'url': final String url}
            when _webUrl(home) != null && _webUrl(url) != null =>
          (home: home, url: url),
        _ => null,
      },
      createdAt: timeAtEpochMillis(json['createdAt']),
      lastActiveAt: timeAtEpochMillis(json['lastActiveAt']),
    );
  }

  /// The id of the entry a serialised tab list marks `active`, if any. The
  /// mark lives in the list rather than beside it, so a list that is dropped
  /// on load takes its active tab with it and leaves no other key changed.
  static TabId? activeIdIn(List<dynamic>? raw) {
    for (final entry in raw ?? const <dynamic>[]) {
      if (entry is Map && entry['active'] == true) {
        return TabId.parse(entry['id']);
      }
    }
    return null;
  }

  /// An http(s) URL with a host, or null: a home URL names the domain a tab
  /// navigates in, so anything else would leave that domain undefined.
  static String? _webUrl(Object? raw) {
    if (raw is! String) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return null;
    return uri.scheme == 'http' || uri.scheme == 'https' ? raw : null;
  }

  @override
  String toString() => 'SiteTab($id, $url'
      '${parentId == null ? '' : ', parent=$parentId'}'
      '${hostSiteId == null ? '' : ', host=$hostSiteId'}'
      '${openerSiteId == null ? '' : ', opener=$openerSiteId'})';
}

/// When the user last had any of [tabs] on screen: its site's last use, which
/// the library lists sites by (WEBSPACE-022) and the home widgets show.
DateTime lastUsedOf(Iterable<SiteTab> tabs) => tabs
    .map((t) => t.lastActiveAt)
    .fold(
      DateTime.fromMillisecondsSinceEpoch(0),
      (a, b) => b.isAfter(a) ? b : a,
    );

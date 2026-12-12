import 'package:webspace/settings/capture.dart';

/// Whether a site's QR share carries a field (QR-001): the site's
/// configuration does; its session, device-local ids, trust given on one
/// device and bytes that would blow the code's capacity do not.
enum QrShare { carried, withheld }

/// Whether a QR scan's review dialog must name a simple boolean protection
/// toggle before a shared site adopts it (QR-008), and in which direction. The
/// review iterates this so a newly carried protection toggle cannot disable a
/// protection the dialog leaves unnamed (SEC: "review parses looser than
/// apply"). Fields that weaken by a non-boolean value (a DNS level below the
/// app's, a non-empty disabled-filter list, a location mode, a kiosk the
/// device can pin) are named by their own special cases in the review, not
/// here.
enum QrReview { none, weakenedWhenOff, grantedWhenOn }

/// Whether a backup carries a field: everything a site's JSON holds, but for
/// trust the user gave other origins on this device (PERM-002).
enum BackupShare { carried, withheld }

/// Every value a site's JSON carries, under the key it is saved by, in the
/// order a save writes them. A save, a read and a QR share each go through
/// this list, so a field added here does not compile until the save and the
/// read answer it, and it says whether a QR carries it.
enum SiteField {
  siteId('siteId', qr: QrShare.withheld),
  initUrl('initUrl', qr: QrShare.carried),
  currentUrl('currentUrl', qr: QrShare.withheld),
  // Session, not configuration (TAB-009).
  tabs('tabs', qr: QrShare.withheld),
  name('name', qr: QrShare.carried),
  pageTitle('pageTitle', qr: QrShare.withheld),
  cookies('cookies', qr: QrShare.withheld),
  proxySettings('proxySettings', qr: QrShare.carried),
  javascriptEnabled('javascriptEnabled', qr: QrShare.carried),
  userAgent('userAgent', qr: QrShare.carried),
  // A read recovers it from the user agent it rendered.
  uaPreset('uaPreset', qr: QrShare.withheld),
  thirdPartyCookiesEnabled('thirdPartyCookiesEnabled',
      qr: QrShare.carried, review: QrReview.grantedWhenOn),
  httpsUpgradeEnabled('httpsUpgradeEnabled',
      qr: QrShare.carried, review: QrReview.weakenedWhenOff),
  incognito('incognito', qr: QrShare.carried),
  alwaysOpenHome('alwaysOpenHome', qr: QrShare.carried),
  kioskMode('kioskMode', qr: QrShare.carried),
  tabsEnabled('tabsEnabled', qr: QrShare.carried),
  signInPopups('signInPopups', qr: QrShare.carried),
  // A scanned site is a new container, which gets its own colour (TAB-018).
  containerColor('containerColor', qr: QrShare.withheld),
  // A webspace's id is this device's own.
  openedFrom('openedFrom', qr: QrShare.withheld),
  language('language', qr: QrShare.carried),
  zoomPercent('zoomPercent', qr: QrShare.carried),
  theme('theme', qr: QrShare.carried),
  // The list blockers' own choices, which Tracking Protection only turns on
  // (ETP-002). Earlier builds always saved the switch, which the umbrella
  // held on, so only one on without the umbrella reads as the site's own.
  clearUrls('clearUrls',
      qr: QrShare.carried,
      review: QrReview.weakenedWhenOff,
      legacyKeys: ['clearUrlEnabled']),
  dnsBlock('dnsBlock',
      qr: QrShare.carried,
      review: QrReview.weakenedWhenOff,
      legacyKeys: ['dnsBlockEnabled']),
  dnsBlockLevel('dnsBlockLevel', qr: QrShare.carried),
  disabledFilterLists('disabledFilterLists', qr: QrShare.carried),
  contentBlock('contentBlock',
      qr: QrShare.carried,
      review: QrReview.weakenedWhenOff,
      legacyKeys: ['contentBlockEnabled']),
  trackingProtectionEnabled('trackingProtectionEnabled',
      qr: QrShare.carried, review: QrReview.weakenedWhenOff),
  lockdownModeEnabled('lockdownModeEnabled',
      qr: QrShare.carried, review: QrReview.weakenedWhenOff),
  localCdnEnabled('localCdnEnabled',
      qr: QrShare.carried, review: QrReview.weakenedWhenOff),
  // Never shared so far: sharing it is its own decision.
  externalLinkMode('externalLinkMode',
      qr: QrShare.withheld, legacyKeys: ['externalLinksInBrowser']),
  fullscreenMode('fullscreenMode', qr: QrShare.carried),
  installedApp('installedApp', qr: QrShare.carried),
  blockScreenshots('blockScreenshots', qr: QrShare.carried),
  // Never shared so far: sharing it is its own decision.
  tabBarButtonCorner('tabBarButtonCorner',
      qr: QrShare.withheld, legacyKeys: ['tabBarButtonOnRight']),
  htmlCachingEnabled('htmlCachingEnabled', qr: QrShare.carried),
  notificationsEnabled('notificationsEnabled',
      qr: QrShare.carried,
      review: QrReview.grantedWhenOn,
      legacyKeys: ['backgroundPoll']),
  backgroundAudioEnabled('backgroundAudioEnabled',
      qr: QrShare.carried, review: QrReview.grantedWhenOn),
  // A remembered decision is trust given one device's prompt.
  protectedContentAllowed('protectedContentAllowed', qr: QrShare.withheld),
  // Each capture kind's own keys, which [keys] names; the virtual sources
  // are local media that would also blow QR capacity.
  captures('captures', qr: QrShare.withheld),
  // What other origins inside the site were answered: this device's trust.
  originChoices('originChoices',
      qr: QrShare.withheld, backup: BackupShare.withheld),
  userScripts('userScripts', qr: QrShare.withheld),
  enabledGlobalScriptIds('enabledGlobalScriptIds', qr: QrShare.withheld),
  // Ids from this device's extension library (WEBEXT-011). Builds before
  // the per-extension default saved the set switched on (WEBEXT-004).
  webExtensionChoices('webExtensionChoices',
      qr: QrShare.withheld, legacyKeys: ['enabledWebExtensions']),
  blockedCookies('blockedCookies', qr: QrShare.withheld),
  locationMode('locationMode', qr: QrShare.carried),
  spoofLatitude('spoofLatitude', qr: QrShare.carried),
  spoofLongitude('spoofLongitude', qr: QrShare.carried),
  spoofAccuracy('spoofAccuracy', qr: QrShare.carried),
  spoofTimezone('spoofTimezone', qr: QrShare.carried),
  spoofTimezoneFromLocation('spoofTimezoneFromLocation', qr: QrShare.carried),
  liveLocationGranularity('liveLocationGranularity', qr: QrShare.carried),
  webRtcPolicy('webRtcPolicy', qr: QrShare.carried),
  // Never shared so far: sharing them is its own decision.
  letterboxEnabled('letterboxEnabled', qr: QrShare.withheld),
  spoofWindowWidth('spoofWindowWidth', qr: QrShare.withheld),
  spoofWindowHeight('spoofWindowHeight', qr: QrShare.withheld),
  // The seed that makes this site's fingerprint differ from every other
  // device's.
  fingerprintResetNonce('fingerprintResetNonce', qr: QrShare.withheld),
  // Base64 PNG bytes: device-local cosmetics, and too big for a QR.
  customIconPng('customIconPng', qr: QrShare.withheld),
  // Learned from the site's own pages; the receiver's copy learns it the
  // same way.
  themeColor('themeColor', qr: QrShare.withheld),
  // Learned from the site's own manifest, as themeColor is.
  manifest('manifest', qr: QrShare.withheld),
  // A scanned code must not make a site claim domains: claims decide where
  // other sites' links and shared URLs go.
  domainClaims('domainClaims', qr: QrShare.withheld),
  // Learned from the site's own answer and this device's yes or no to it;
  // another device learns and asks again (ONION-008).
  onionLocation('onionLocation',
      qr: QrShare.withheld, backup: BackupShare.withheld),
  // Whether a redirected domain was already offered is local prompt history.
  offeredRedirectDomains('offeredRedirectDomains', qr: QrShare.withheld),
  routeOutboundLinks('routeOutboundLinks', qr: QrShare.carried),
  // Each entry names a device-local siteId (QR-003).
  outboundPreferences('outboundPreferences', qr: QrShare.withheld),
  // How to search the site: configuration, no site ids (LIR-031).
  searchAddress('searchAddress', qr: QrShare.carried),
  searchesWeb('searchesWeb', qr: QrShare.carried),
  // Learned from the site's own pages; the receiver's copy learns it the
  // same way (LIR-035).
  discoveredSearchAddress('discoveredSearchAddress', qr: QrShare.withheld),
  discoveredSearchesWeb('discoveredSearchesWeb', qr: QrShare.withheld),
  // Device-local site ids (QR-003).
  searchSites('searchSites', qr: QrShare.withheld),
  searchDefault('searchDefault', qr: QrShare.withheld);

  const SiteField(
    this.key, {
    required this.qr,
    this.review = QrReview.none,
    this.legacyKeys = const [],
    this.backup = BackupShare.carried,
  });

  /// The key a save writes. [captures] names its group with it and writes
  /// each kind's own keys instead.
  final String key;

  final QrShare qr;

  /// Whether the QR review names this toggle, and in which direction (QR-008).
  final QrReview review;

  final BackupShare backup;

  /// Older names a read still takes and a save no longer writes.
  final List<String> legacyKeys;

  /// Every key a save may write for this field.
  List<String> get keys => this == captures
      ? [for (final kind in CaptureKind.values) ...kind.jsonKeys]
      : [key];

  /// Every older key a read still takes for this field.
  List<String> get oldKeys => this == captures
      ? [for (final kind in CaptureKind.values) ?kind.legacyAllowedKey]
      : legacyKeys;
}

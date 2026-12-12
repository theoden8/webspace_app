/// The per-site override rules: what a site runs with, as a pure function of
/// what it stores and what overrides it. WebViewModel's `effective*` getters
/// and the settings screens both read them, so what a screen shows is what
/// the webview runs with, and each rule is stated once.
library;

import 'package:webspace/settings/filter_list_id.dart';
import 'package:webspace/settings/capture.dart';
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/services/user_agent_classifier.dart';
import 'package:webspace/settings/scoped.dart';

/// What Tracking Protection holds a subordinate setting at while it is on.
/// The stored value survives underneath, so turning the umbrella off restores
/// the user's own choice rather than resetting it.
enum TrackingProtectionForce {
  /// ETP-002: the one list-based blocker it still holds on.
  localCdn(forcedTo: true),

  /// ETP-030: turning the umbrella off to make a site work must not be what
  /// moves a login page to cleartext, so off leaves the stored value.
  httpsUpgrade(forcedTo: true),

  /// ETP-024: the oldest cross-site tracking channel, forced off.
  thirdPartyCookies(forcedTo: false);

  const TrackingProtectionForce({required this.forcedTo});

  final bool forcedTo;

  bool resolve({required bool stored,required bool trackingProtection}) =>
      trackingProtection ? forcedTo : stored;
}

/// ARCH-006: an archive-tier site never reaches OS-level UI, a device, or
/// disk outside the archive's keyspace. Each fold keeps the stored value for
/// when the site leaves the archive.
abstract final class ArchiveFold {
  /// The capture popups, the file picker and Android's OS permission dialog
  /// are OS-level UI, so every kind is blocked without prompting.
  static CaptureGrants captures(
    CaptureGrants stored, {
    required bool archived,
  }) => archived ? stored.blocked() : stored;

  static bool notifications({required bool stored,required bool archived}) =>
      stored && !archived;

  static bool backgroundAudio({required bool stored,required bool archived}) =>
      stored && !archived;

  static bool localCdn({required bool stored,required bool archived}) =>
      stored && !archived;

  static bool incognito({required bool stored,required bool archived}) =>
      stored || archived;

  /// Both blocker masks leave a trace outside the archive's keyspace: a
  /// per-site level pins a downloaded level file, a per-site list selection
  /// rewrites the shared engine cache. Archive sites run the app-wide ones.
  static int? dnsBlockLevel(int? stored, {required bool archived}) =>
      archived ? null : stored;

  static Set<FilterListId> disabledFilterLists(Set<FilterListId> stored,
          {required bool archived}) =>
      archived ? const <FilterListId>{} : stored;

  /// Launching the system browser crosses the archive's isolation boundary;
  /// blocking crosses nothing and stays.
  static ExternalLinkMode externalLinks(
    ExternalLinkMode stored, {
    required bool archived,
  }) => archived && stored == ExternalLinkMode.browser
      ? ExternalLinkMode.inApp
      : stored;
}

/// Protected content (Widevine/EME): denied without a prompt on an
/// archive-tier site and under Tracking Protection; otherwise the stored
/// decision, null being "ask".
bool? resolveProtectedContent({
  required bool? stored,
  required bool archived,
  required bool trackingProtection,
}) => archived || trackingProtection ? false : stored;

/// A setting Tracking Protection turns on without holding it there: a site
/// with no choice of its own follows the umbrella, and a choice it makes wins
/// either way, so a site can leave the one that breaks it and keep the rest.
/// ClearURLs, the DNS blocklist and the content blocker (ETP-002), and
/// WebKit's Lockdown Mode (ETP-032).
bool resolveFollowingTrackingProtection({
  required Scoped<bool> choice,
  required bool trackingProtection,
}) => choice.resolve(trackingProtection);

/// Kiosk mode locks the shell on a shortcut launch (KIOSK-001), so where no
/// shortcut can be added (HS-004) a site is no kiosk whatever it stores, and
/// the stored choice comes back on a device that takes shortcuts.
bool resolveKiosk({required bool stored, required bool shortcutsOffered}) =>
    stored && shortcutsOffered;

/// A kiosk site runs as one page, never with tabs (TAB-013).
bool resolveTabs({required bool tabs, required bool kiosk}) => tabs && !kiosk;

/// Routing is an option of the in-app mode (LIR-014). Following the app's
/// external-link policy also inherits its routing, so no hidden override acts.
bool resolveRouteOutboundLinks({
  required bool route,
  required bool appRoute,
  required bool followsAppLinks,
  required ExternalLinkMode mode,
}) => mode == ExternalLinkMode.inApp &&
    (followsAppLinks ? appRoute : route);

/// Incognito drops the stored URL on every restart, so the site opens at its
/// home page whatever Always open Home stores.
bool resolveAlwaysOpenHome({
  required bool alwaysOpenHome,
  required bool incognito,
}) => alwaysOpenHome || incognito;

/// Whether an installed-app site's pages are told so (PWA-001). Under
/// Tracking Protection only where the browser they see could have installed
/// it (PWA-004), so the answer never contradicts the user agent; the bar's
/// colour, which the site never sees, does not depend on this.
bool resolveStandalone({
  required bool installedApp,
  required bool trackingProtection,
  required String? presentedUserAgent,
}) =>
    installedApp &&
    (!trackingProtection || installsWebApps(presentedUserAgent));

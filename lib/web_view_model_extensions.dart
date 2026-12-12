import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/web_extension_attach_engine.dart';
import 'package:webspace/services/web_extension_grants_engine.dart'
    show ExtensionSite;
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/settings/scoped.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/web_view_model.dart';

/// Which imported web extensions the site runs, and where.
extension WebViewModelExtensions on WebViewModel {
  /// What the site's webviews load of the extension library (WEBEXT-016),
  /// and why none when none: the posture's and the Extensions row's answer.
  ExtensionAttach get extensionPlan => planExtensionAttach((
        offered: webExtensionsOffered,
        archived: isArchiveTier,
        kiosk: effectiveKioskMode,
        incognito: effectiveIncognito,
        choices: webExtensionChoices,
        library: WebExtensionLibrary.instance.loadable,
        claims: effectiveDomainClaims,
      ));

  /// The site as an extension's listing names it (WEBEXT-019); null for one
  /// that runs none whatever it switches on (WEBEXT-009).
  ExtensionSite? get extensionSite => switch (extensionPlan) {
        NoExtensions(
          reason: NoExtensionsReason.archive || NoExtensionsReason.kiosk,
        ) =>
          null,
        _ => (id: siteId, name: getDisplayName(), claims: effectiveDomainClaims),
      };

  /// Where this site's extensions keep what they store and open their pages
  /// under [isolation] (WEBEXT-008); null where they keep nothing.
  ExtensionHome? extensionHome(Isolation isolation) => extensionHomeOf(
        extensionPlan,
        container: boundContainerId(isolation),
      );
}

/// The user's sites as App Settings > Extensions switches an extension on
/// each (WEBEXT-023), and what the page does once a site's choice changes:
/// lets go of its webview, so the next one built runs what it chose, and
/// saves the sites.
final class ExtensionSiteSwitches {
  const ExtensionSiteSwitches({required this.sites, required this.changed});

  /// No sites, for a screen shown apart from the page.
  static const none = ExtensionSiteSwitches(sites: [], changed: _unheard);

  final List<WebViewModel> sites;
  final void Function(WebViewModel site) changed;

  /// The sites an extension's listing names: those that can run one
  /// (WEBEXT-019).
  List<ExtensionSite> get reach => [
        for (final site in sites) ?site.extensionSite,
      ];

  /// Sets [site]'s choice for [id] and tells the page.
  void choose(
    WebViewModel site, {
    required WebExtensionId id,
    required Scoped<bool> choice,
  }) {
    site.webExtensionChoices = choicesWith(
      site.webExtensionChoices,
      id: id,
      choice: choice,
    );
    changed(site);
  }
}

void _unheard(WebViewModel _) {}

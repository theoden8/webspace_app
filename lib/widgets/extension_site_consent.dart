import 'package:flutter/widgets.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/domain_claim.dart';
import 'package:webspace/services/web_extension_grants_engine.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/widgets/confirm_dialog.dart';

/// What [entry] gets on a site claiming [claims], as its webviews would
/// grant it, shown before it is switched on there (WEBEXT-004); true once
/// the user accepts.
Future<bool> confirmExtensionOnSite(
  BuildContext context, {
  required WebExtensionEntry entry,
  required List<DomainClaim> claims,
}) {
  final loc = AppLocalizations.of(context);
  final grants = planExtensionGrants(entry, claims: claims);
  final patterns = grants.matchPatterns.toList()..sort();
  final permissions = grants.permissions.toList()..sort();
  return confirm(
    context,
    title: loc.siteExtensionsConsentTitle(entry.name),
    body: Localized.joined([
      patterns.isEmpty
          ? loc.siteExtensionsConsentReachesNothing
          : loc.siteExtensionsConsentReaches(patterns.join(', ')),
      permissions.isEmpty
          ? loc.siteExtensionsConsentNoPermissions
          : loc.siteExtensionsConsentPermissions(permissions.join(', ')),
    ], by: Joined.paragraphs),
    confirmLabel: loc.siteExtensionsSwitchOn,
    destructive: false,
  );
}

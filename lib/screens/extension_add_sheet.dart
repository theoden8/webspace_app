import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/web_extension_ability_engine.dart';
import 'package:webspace/services/web_extension_grants_engine.dart'
    show siteReach;
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/web_extension_search_engine.dart'
    show WebKitFit, webKitFitOf;
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/settings/web_extension_source.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/extension_abilities.dart';
import 'package:webspace/widgets/extension_asks.dart';

/// What the user chose in the summary shown before an extension is added.
sealed class AddChoice {
  const AddChoice();
}

/// Add it, switched on for [sites], and for every site where [everySite].
final class AddOn extends AddChoice {
  const AddOn({required this.sites, required this.everySite});

  final Set<SiteId> sites;
  final bool everySite;
}

/// Add the extension [source] publishes in its place, as from its link.
final class AddInstead extends AddChoice {
  const AddInstead(this.source);

  final AmoSource source;
}

/// What the user sees before [package] from [source] is added (WEBEXT-002,
/// WEBEXT-023): what it asks for, what it is not given here, one that runs
/// fully in its place where one is known, and the user's sites to switch it
/// on for, those it asks to reach ticked; null when they cancel.
Future<AddChoice?> showExtensionAddSheet(
  BuildContext context, {
  required ExtensionPackage package,
  required ExtensionSource? source,
  required ExtensionSiteSwitches sites,
}) => showModalBottomSheet<AddChoice>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _AddSheet(package: package, source: source, sites: sites),
);

class _AddSheet extends StatefulWidget {
  const _AddSheet({
    required this.package,
    required this.source,
    required this.sites,
  });

  final ExtensionPackage package;
  final ExtensionSource? source;
  final ExtensionSiteSwitches sites;

  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  late final List<WebViewModel> _switchable = [
    for (final site in widget.sites.sites)
      if (site.extensionSite != null) site,
  ];

  /// The sites it asks to reach by name; none for one that asks for every
  /// site, which the user picks among.
  late final Set<SiteId> _picked = switch (siteReach(
    widget.package.manifest.hosts,
    sites: widget.sites.reach,
  )) {
    (everySite: true, runsOn: _, unclaimed: _) => <SiteId>{},
    (everySite: false, :final runsOn, unclaimed: _) => {
      for (final site in runsOn) site.id,
    },
  };

  bool _everySite = false;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final manifest = widget.package.manifest;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final partly =
        webKitFitOf(permissions: manifest.permissions) == WebKitFit.partly;
    final instead = partly ? runsFullyInstead(widget.source) : null;
    final count = _picked.length;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            Spacing.lg,
            0,
            Spacing.lg,
            Spacing.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                loc.extensionsAddTitle(manifest.name),
                style: theme.textTheme.titleLarge,
              ),
              Text(
                Localized.joined([
                  loc.extensionsVersion(manifest.version),
                  if (widget.source case final source?)
                    Localized.verbatim(source.label),
                ], by: Joined.list),
                style: muted,
              ),
              if (manifest.description case final description?
                  when description.isNotEmpty) ...[
                const SizedBox(height: Spacing.sm),
                Text(Localized.verbatim(description)),
              ],
              if (partly) ...[
                const SizedBox(height: Spacing.md),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.warning.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(Spacing.md),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          loc.extensionsFitPartly,
                          style: theme.textTheme.titleSmall,
                        ),
                        ExtensionAbilities(
                          permissions: manifest.permissions,
                          hosts: manifest.hosts,
                          refusedOnly: true,
                        ),
                        if (instead case (:final source, :final name))
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  loc.extensionsRunsFullyInstead(name),
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(context, AddInstead(source)),
                                child: Text(loc.extensionsSeeIt),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: Spacing.md),
              for (final line in [
                ...extensionAsks(
                  permissions: manifest.permissions,
                  hosts: manifest.hosts,
                  loc: loc,
                ),
                loc.extensionsOnlyItsSite,
                if (manifest.background == ExtensionBackground.persistentPage)
                  loc.extensionsAlwaysLoaded,
                if (widget.package.signatureUnchecked)
                  loc.extensionsSignatureUnchecked,
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: Spacing.xs),
                  child: Text(line, style: muted),
                ),
              const SizedBox(height: Spacing.sm),
              Text(loc.extensionsTurnOnFor, style: theme.textTheme.titleSmall),
              for (final site in _switchable)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(Localized.verbatim(site.getDisplayName())),
                  value: _everySite || _picked.contains(site.siteId),
                  onChanged: _everySite
                      ? null
                      : (on) => setState(() {
                          if (on ?? false) {
                            _picked.add(site.siteId);
                          } else {
                            _picked.remove(site.siteId);
                          }
                        }),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(loc.extensionsEverySiteAndLater),
                subtitle: _everySite
                    ? Text(loc.extensionsEverySiteConsentBody)
                    : null,
                value: _everySite,
                onChanged: (on) => setState(() => _everySite = on ?? false),
              ),
              const SizedBox(height: Spacing.sm),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: Spacing.sm,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(loc.commonCancel),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(
                      context,
                      AddOn(
                        sites: _everySite ? const {} : Set.of(_picked),
                        everySite: _everySite,
                      ),
                    ),
                    child: Text(
                      !_everySite && count > 0
                          ? loc.extensionsAddOnSites(count)
                          : loc.commonAdd,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

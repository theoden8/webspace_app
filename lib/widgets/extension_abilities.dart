import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/web_extension_ability_engine.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';

extension ExtensionAbilityLabel on ExtensionAbility {
  /// The ability in plain words, as a row of "What it may do here" says it.
  Localized label(AppLocalizations loc) => switch (this) {
    ExtensionAbility.changesPages => loc.extensionsAbilityChangesPages,
    ExtensionAbility.keepsData => loc.extensionsAbilityKeepsData,
    ExtensionAbility.seesTabs => loc.extensionsAbilitySeesTabs,
    ExtensionAbility.runsScripts => loc.extensionsAbilityRunsScripts,
    ExtensionAbility.addsMenus => loc.extensionsAbilityAddsMenus,
    ExtensionAbility.usesCookies => loc.extensionsAbilityUsesCookies,
    ExtensionAbility.blocksByRules => loc.extensionsAbilityBlocksByRules,
    ExtensionAbility.watchesRequests => loc.extensionsAbilityWatchesRequests,
    ExtensionAbility.blocksRequests => loc.extensionsAbilityBlocksRequests,
    ExtensionAbility.runsOnTimer => loc.extensionsAbilityRunsOnTimer,
    ExtensionAbility.copies => loc.extensionsAbilityCopies,
  };
}

/// What an extension asking for [permissions] and [hosts] may do here
/// (WEBEXT-023): a row for each thing it asks to do, ticked when it is
/// given and crossed out when not, what does a refused job instead, and the
/// permissions it is not given that no row names. With [refusedOnly], the
/// rows it is not given alone, as the summary before it is added shows them.
class ExtensionAbilities extends StatelessWidget {
  const ExtensionAbilities({
    super.key,
    required this.permissions,
    required this.hosts,
    required this.refusedOnly,
  });

  final Set<String> permissions;
  final Set<String> hosts;
  final bool refusedOnly;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final (:lines, :otherRefused) = abilitiesOf(
      permissions: permissions,
      hosts: hosts,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (:ability, :given) in lines)
          if (!given || !refusedOnly)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    given ? Icons.check : Icons.close,
                    size: IconSizes.inline,
                    color: given
                        ? theme.colorScheme.primary
                        : theme.colorScheme.warning,
                  ),
                  const SizedBox(width: Spacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(ability.label(loc)),
                        if (!given &&
                            ability == ExtensionAbility.blocksRequests)
                          Text(loc.extensionsBlockerInstead, style: muted),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        if (otherRefused.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
            child: Text(
              loc.extensionsNotGiven(otherRefused.join(', ')),
              style: muted,
            ),
          ),
      ],
    );
  }
}

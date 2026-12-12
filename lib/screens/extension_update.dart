import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/platform/host_platform.dart' show IOException;
import 'package:webspace/screens/app_extensions.dart'
    show PackageRefusalLabel, ReleaseProblemLabel;
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/web_extension_source_engine.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/widgets/confirm_dialog.dart';
import 'package:webspace/widgets/toast.dart';

/// Downloads [entry]'s update and installs it, once the user accepts what
/// it asks for beyond the installed version (WEBEXT-018), and says what came
/// of it. The extension's page and the library's Update run it, each told
/// through [onReading] while the update is read or written, which is never
/// while the user is asked.
Future<void> updateExtension(
  BuildContext context, {
  required WebExtensionEntry entry,
  required ValueChanged<bool> onReading,
}) async {
  final library = WebExtensionLibrary.instance;
  final loc = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  onReading(true);
  try {
    final ExtensionPackage package;
    switch (await library.prepareUpdate(entry.id)) {
      case UpdateUnreachable(:final reason):
        messenger.toast(loc.extensionsLinkUnreachable(reason));
        return;
      case UpdateNoRelease(:final why):
        messenger.toast(loc.extensionsLinkNoRelease(why.label(loc)));
        return;
      case UpdateNotAPackage(:final why):
        messenger.toast(loc.extensionsRefused(why.label(loc)));
        return;
      case UpdateReady(package: final ready, :final asks):
        if (!context.mounted) return;
        onReading(false);
        if (asks case AsksMore(:final permissions, :final hosts)
            when !await _acceptMore(
              context,
              entry: entry,
              permissions: permissions,
              hosts: hosts,
            )) {
          return;
        }
        package = ready;
        onReading(true);
    }
    final updated = await library.install(entry.id, package: package);
    messenger.toast(loc.extensionsUpdated(updated.name, updated.version));
  } on IOException catch (e) {
    messenger.toast(loc.extensionsImportFailed('$e'));
  } finally {
    onReading(false);
  }
}

/// What an update asks for beyond the installed version, which every site
/// that runs it would get (WEBEXT-018).
Future<bool> _acceptMore(
  BuildContext context, {
  required WebExtensionEntry entry,
  required Set<String> permissions,
  required Set<String> hosts,
}) {
  final loc = AppLocalizations.of(context);
  return confirm(
    context,
    title: loc.extensionsUpdateAsksTitle(entry.name),
    body: Localized.joined([
      loc.extensionsUpdateAsksBody,
      if (permissions.isNotEmpty)
        loc.extensionsAsks((permissions.toList()..sort()).join(', ')),
      if (hosts.isNotEmpty)
        loc.extensionsReaches((hosts.toList()..sort()).join(', ')),
    ], by: Joined.paragraphs),
    confirmLabel: loc.extensionsUpdate,
    destructive: false,
  );
}

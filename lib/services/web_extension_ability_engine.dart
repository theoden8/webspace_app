/// What an imported extension can do here, in the user's words rather than
/// its permissions' names (WEBEXT-023): each thing it asks to do, given or
/// not as [grantablePermissions] decides; what WebKit's notes on reading it
/// mean; and, for one that runs in part, one that runs fully in its place.
library;

import 'package:webspace/services/web_extension_grants_engine.dart'
    show refusedPermissions;
import 'package:webspace/settings/web_extension_source.dart';

/// A thing an extension may ask to do, by the permissions that ask for it.
enum ExtensionAbility {
  /// It asks for pages; on a site it reaches only that site's own.
  changesPages({}),
  keepsData({'storage', 'unlimitedStorage'}),
  seesTabs({'tabs', 'activeTab'}),
  runsScripts({'scripting'}),
  addsMenus({'contextMenus', 'menus'}),
  usesCookies({'cookies'}),
  blocksByRules({
    'declarativeNetRequest',
    'declarativeNetRequestFeedback',
    'declarativeNetRequestWithHostAccess',
  }),
  watchesRequests({'webRequest', 'webNavigation'}),
  blocksRequests({'webRequestBlocking'}),
  runsOnTimer({'alarms'}),
  copies({'clipboardWrite'});

  const ExtensionAbility(this.permissions);

  /// The API permissions that ask for it.
  final Set<String> permissions;

  /// Whether an extension asking for [permissions] and [hosts] asks for it.
  bool askedBy({
    required Set<String> permissions,
    required Set<String> hosts,
  }) => switch (this) {
    changesPages => hosts.isNotEmpty,
    keepsData ||
    seesTabs ||
    runsScripts ||
    addsMenus ||
    usesCookies ||
    blocksByRules ||
    watchesRequests ||
    blocksRequests ||
    runsOnTimer ||
    copies => permissions.any(this.permissions.contains),
  };
}

/// One thing an extension asks to do, and whether it is given here.
typedef AbilityLine = ({ExtensionAbility ability, bool given});

/// What an extension asking for [permissions] and [hosts] can do here: the
/// lines it is given, then those it is not, each in [ExtensionAbility]'s
/// order; and the permissions it is not given that no line names, sorted.
({List<AbilityLine> lines, List<String> otherRefused}) abilitiesOf({
  required Set<String> permissions,
  required Set<String> hosts,
}) {
  final refused = refusedPermissions(permissions);
  final lines = [
    for (final ability in ExtensionAbility.values)
      if (ability.askedBy(permissions: permissions, hosts: hosts))
        (
          ability: ability,
          given: refused.intersection(ability.permissions).isEmpty,
        ),
  ];
  final named = {for (final a in ExtensionAbility.values) ...a.permissions};
  return (
    lines: [...lines.where((l) => l.given), ...lines.where((l) => !l.given)],
    otherRefused: refused.difference(named).toList()..sort(),
  );
}

/// What one of WebKit's notes on reading an extension means for the user.
enum WebKitNote {
  /// A keyboard shortcut in its `commands` entry was left out; the rest of
  /// it runs.
  shortcutsSkipped(harmless: true),

  /// An icon it names could not be read; it runs without it.
  iconUnread(harmless: true),

  /// A note this app does not read, shown as WebKit wrote it.
  other(harmless: false);

  const WebKitNote({required this.harmless});

  /// Whether the extension runs as it would without the note.
  final bool harmless;
}

/// What WebKit's [message] means. WebKit words its notes in the system's
/// language, so a note is told by the manifest key it names, which WebKit
/// keeps in backticks in every language; one naming none is [WebKitNote.other].
WebKitNote readWebKitNote(String message) {
  if (message.contains('`commands`')) return WebKitNote.shortcutsSkipped;
  if (const [
    '`icons`',
    '`icon_variants`',
    '`default_icon`',
  ].any(message.contains)) {
    return WebKitNote.iconUnread;
  }
  return WebKitNote.other;
}

/// An extension that runs fully here, by the same author, in place of one
/// from [source] that runs in part; null where none is known. Each pair is
/// one whose replacement asks for nothing [refusedPermissions] refuses, as
/// its listing said when it was paired.
({AmoSource source, String name})? runsFullyInstead(ExtensionSource? source) =>
    switch (source) {
      AmoSource(slug: 'ublock-origin') => (
        source: AmoSource(slug: SourceName('ublock-origin-lite')),
        name: 'uBlock Origin Lite',
      ),
      AmoSource() || GitHubSource() || null => null,
    };

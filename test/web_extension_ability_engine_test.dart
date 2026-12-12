import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/web_extension_ability_engine.dart';
import 'package:webspace/services/web_extension_grants_engine.dart';
import 'package:webspace/settings/web_extension_source.dart';

void main() {
  group('WEBEXT-023 what an extension can do here, in plain words', () {
    test('every permission WebKit gives is one ability\'s, and no other', () {
      for (final permission in grantablePermissions) {
        expect(
          [
            for (final ability in ExtensionAbility.values)
              if (ability.permissions.contains(permission)) ability,
          ],
          hasLength(1),
          reason: '$permission is named by exactly one ability',
        );
      }
    });

    test('an ability is given whole or refused whole', () {
      for (final ability in ExtensionAbility.values) {
        final given = ability.permissions.intersection(grantablePermissions);
        expect(
          given.isEmpty || given.length == ability.permissions.length,
          isTrue,
          reason: '${ability.name} mixes given and refused permissions',
        );
      }
    });

    test('uBlock Origin is given what WebKit gives, and told the rest', () {
      final read = abilitiesOf(
        permissions: const {
          'alarms',
          'dns',
          'menus',
          'privacy',
          'storage',
          'tabs',
          'webRequest',
          'webRequestBlocking',
        },
        hosts: const {'<all_urls>'},
      );
      expect(read.lines, const [
        (ability: ExtensionAbility.changesPages, given: true),
        (ability: ExtensionAbility.keepsData, given: true),
        (ability: ExtensionAbility.seesTabs, given: true),
        (ability: ExtensionAbility.addsMenus, given: true),
        (ability: ExtensionAbility.watchesRequests, given: true),
        (ability: ExtensionAbility.runsOnTimer, given: true),
        (ability: ExtensionAbility.blocksRequests, given: false),
      ]);
      expect(read.otherRefused, ['dns', 'privacy']);
    });

    test('one that asks for nothing can do nothing here', () {
      final read = abilitiesOf(permissions: const {}, hosts: const {});
      expect(read.lines, isEmpty);
      expect(read.otherRefused, isEmpty);
    });

    test('WebKit\'s notes are read by the manifest key they name, in any '
        'language', () {
      expect(
        readWebKitNote(
          'Empty or invalid command in the `commands` manifest entry.',
        ),
        WebKitNote.shortcutsSkipped,
      );
      expect(
        readWebKitNote('Entrée de manifeste `commands` non valide.'),
        WebKitNote.shortcutsSkipped,
      );
      expect(
        readWebKitNote('Failed to load images in `icons` manifest entry.'),
        WebKitNote.iconUnread,
      );
      expect(
        readWebKitNote(
          'Empty or invalid `default_icon` for the `action` manifest entry.',
        ),
        WebKitNote.iconUnread,
      );
      expect(
        readWebKitNote('Unsupported permission: webRequestBlocking'),
        WebKitNote.other,
      );
      expect(WebKitNote.other.harmless, isFalse);
    });

    test('uBlock Origin points to uBlock Origin Lite, which asks for nothing '
        'WebKit refuses', () {
      final instead = runsFullyInstead(
        AmoSource(slug: SourceName('ublock-origin')),
      );
      expect(instead?.name, 'uBlock Origin Lite');
      expect(instead?.source.slug, 'ublock-origin-lite');
      expect(
        refusedPermissions(const {
          'activeTab',
          'alarms',
          'declarativeNetRequest',
          'scripting',
          'storage',
          'unlimitedStorage',
          '<all_urls>',
        }),
        isEmpty,
        reason: 'what uBlock Origin Lite asked for when it was paired',
      );
      expect(
        runsFullyInstead(AmoSource(slug: SourceName('adnauseam'))),
        isNull,
      );
      expect(runsFullyInstead(null), isNull);
    });
  });
}

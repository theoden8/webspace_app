// The list follows the site on screen (WEBSPACE-021), in the running app:
// the header's selector, the webspace a site remembers, and a launch from a
// notification or a home screen shortcut.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/services/shortcut_service.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/site_sidebar.dart';
import 'package:webspace/widgets/webspace_card.dart';
import 'package:webspace/widgets/webspace_group_tile.dart';
import 'package:webspace/widgets/webspace_picker.dart';

import 'helpers/localized.dart';
import 'helpers/real_app.dart';

const wide = Size(1200, 900);

Finder inSidebar(Finder matching) =>
    find.descendant(of: find.byType(SiteSidebar).first, matching: matching);

Future<String?> savedWebspace() async =>
    (await SharedPreferences.getInstance()).getString('selectedWebspaceId');

void main() {
  late WebViewModel docs, mail;
  late Webspace work, personal, travel;

  setUp(() {
    docs = WebViewModel(initUrl: 'https://docs.test', name: 'Docs');
    mail = WebViewModel(initUrl: 'https://mail.test', name: 'Mail');
    work = Webspace(name: 'Work', siteIds: [docs.siteId, mail.siteId]);
    personal = Webspace(name: 'Personal', siteIds: [docs.siteId]);
    travel = Webspace(name: 'Travel', siteIds: [mail.siteId]);
  });

  Future<void> start(WidgetTester tester,
      {Map<String, Object> prefs = const {},
      Size size = wide,
      String? launchedByNotificationFor}) async {
    setViewSize(tester, size: size);
    await pumpRealApp(
      tester,
      sites: [docs, mail],
      webspaces: [work, personal, travel],
      prefs: {
        'legacyDesign': false,
        'siteNavigation': 'sidebar',
        'sidebarState': 'open',
        ...prefs,
      },
      launchedByNotificationFor: launchedByNotificationFor,
    );
  }

  testWidgets('WEBSPACE-021 the selector under the logo switches the '
      'webspace in place and leaves the sidebar open', (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');

    await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
    await settleRealApp(tester);
    expect(find.byType(WebspacePicker), findsOneWidget);
    expect(inSidebar(find.text('Add Site')), findsNothing,
        reason: 'the webspaces stand in for the sites and their Add Site');

    await tester.tap(find.byKey(Key('webspace_pick_${travel.id}')));
    await settleRealApp(tester);
    expect(find.byType(WebspacePicker), findsNothing);
    expect(find.byType(SiteSidebar), findsWidgets);
    expect(
        find.descendant(
            of: find.byKey(const Key('drawer_webspace_selector')),
            matching: find.textContaining('Travel', findRichText: true)),
        findsOneWidget);
    expect(inSidebar(find.textContaining('Docs')), findsNothing,
        reason: 'Travel lists Mail alone; Docs, on screen, is not in it');
    expect(await savedWebspace(), travel.id);
  });

  testWidgets('WEBSPACE-021 collapsing the sidebar goes back to the latest '
      'webspace it showed that holds the site on screen', (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    Future<void> pick(Webspace ws) async {
      await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
      await settleRealApp(tester);
      await tester.tap(find.byKey(Key('webspace_pick_${ws.id}')));
      await settleRealApp(tester);
    }

    await pick(personal);
    await pick(travel);
    expect(await savedWebspace(), travel.id);

    await tester.tap(find.byTooltip('Collapse to the rail').first);
    await settleRealApp(tester);

    expect(await savedWebspace(), personal.id,
        reason: 'Personal, picked after Docs was opened from Work, is the '
            'latest that holds Docs; Travel leaves it out');
  });

  testWidgets('WEBSPACE-021 the way back leaves the webspace as it was',
      (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
    await settleRealApp(tester);
    await tester.tap(find.byKey(const Key('webspace_picker_back')));
    await settleRealApp(tester);
    expect(find.byType(WebspacePicker), findsNothing);
    expect(await savedWebspace(), work.id);
  });

  testWidgets('WEBSPACE-021 the selector, tapped again, goes back to the '
      'sites', (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    final selector = inSidebar(find.byTooltip('Choose webspace'));
    await tester.tap(selector);
    await settleRealApp(tester);
    expect(find.byType(WebspacePicker), findsOneWidget);
    await tester.tap(selector);
    await settleRealApp(tester);
    expect(find.byType(WebspacePicker), findsNothing);
    expect(inSidebar(find.text('Add Site')), findsOneWidget);
    expect(await savedWebspace(), work.id);
  });

  testWidgets('WEBSPACE-021 in the library design the webspaces show as the '
      'library shows them, a folder of site icons each', (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
    await settleRealApp(tester);
    final picker = find.byType(WebspacePicker);
    expect(
        find.descendant(of: picker, matching: find.byType(WebspaceGroupTile)),
        findsNWidgets(4),
        reason: 'All, Work, Personal, Travel');
    await tester.tap(find.descendant(
        of: picker,
        matching: find.byKey(Key('webspace_pick_${travel.id}'))));
    await settleRealApp(tester);
    expect(await savedWebspace(), travel.id);
  });

  testWidgets('WEBSPACE-021 in the library design the webspaces take the '
      'library\'s layout and its switch', (tester) async {
    await start(tester, prefs: {'libraryWebspaceLayout': 'list'});
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
    await settleRealApp(tester);
    final picker = find.byType(WebspacePicker);
    Iterable<double> forms() => tester
        .widgetList<WebspaceGroupTile>(
            find.descendant(of: picker, matching: find.byType(WebspaceGroupTile)))
        .map((t) => t.list);
    expect(forms(), everyElement(1.0), reason: 'List lays them out as rows');
    await tester.tap(
        find.descendant(of: picker, matching: find.byTooltip('Grid view')));
    await settleRealApp(tester);
    expect(forms(), everyElement(0.0), reason: 'Grid lays them out as icons');
    expect((await SharedPreferences.getInstance())
        .getString('libraryWebspaceLayout'), 'grid');
  });

  testWidgets('WEBSPACE-021 in the legacy design the webspaces show as its '
      'drawer shows sites: a row each while they fit, packed into tiles in '
      'columns when they do not', (tester) async {
    Future<List<Rect>> picks(Size size) async {
      await start(tester, size: size, prefs: {'legacyDesign': true});
      await openWebspace(tester, name: 'Work');
      await openSiteFromDrawer(tester, name: 'Docs');
      await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
      await settleRealApp(tester);
      final picker = find.byType(WebspacePicker);
      expect(find.descendant(of: picker, matching: find.byType(WebspaceCard)),
          findsNothing);
      expect(
          find.descendant(of: picker, matching: find.byType(WebspaceGroupTile)),
          findsNothing);
      return [
        for (final ws in [personal, work, travel])
          tester.getRect(find.byKey(Key('webspace_pick_${ws.id}'))),
      ];
    }

    final roomy = await picks(wide);
    expect({for (final r in roomy) r.left}, hasLength(1),
        reason: 'one column while they fit');
    expect(roomy.first.width, greaterThan(roomy.first.height * 1.5),
        reason: 'a wide row, as a site\'s');

    final short = await picks(const Size(1200, 420));
    expect({for (final r in short) r.left}.length, greaterThan(1),
        reason: 'packed into columns');
    expect(short.first.width, lessThan(short.first.height * 1.5),
        reason: 'a tile, its icon over its name');
  });

  testWidgets('WEBSPACE-021 a site opened from the list remembers the '
      'webspace it was opened from, and saves it', (tester) async {
    await start(tester);
    await openWebspace(tester, name: 'Travel');
    await openSiteFromDrawer(tester, name: 'Mail');
    expect(appSite('Mail').openedFrom, travel.id);
    final saved = (await SharedPreferences.getInstance())
        .getStringList('webViewModels')!
        .singleWhere((raw) => raw.contains(mail.siteId));
    expect(saved, contains('"openedFrom":"${travel.id}"'));
  });

  testWidgets('WEBSPACE-021 a notification brings the list to the webspace '
      'the site was last opened from', (tester) async {
    mail.openedFrom = travel.id;
    await start(tester,
        prefs: {'selectedWebspaceId': personal.id},
        launchedByNotificationFor: mail.siteId);
    expect(await savedWebspace(), travel.id);
    expect(find.text('Switched to Travel to open in Mail'), findsOneWidget);
  });

  testWidgets('WEBSPACE-021 a named webspace that holds the site stays',
      (tester) async {
    mail.openedFrom = travel.id;
    await start(tester,
        prefs: {'selectedWebspaceId': work.id},
        launchedByNotificationFor: mail.siteId);
    expect(await savedWebspace(), work.id);
  });

  group('a home screen shortcut', () {
    const channel = MethodChannel('org.codeberg.theoden8.webspace/shortcuts');

    Future<void> tapShortcut(WidgetTester tester, {required WebViewModel site}) async {
      Map<String, String>? pending = {
        'siteId': site.siteId,
        'url': site.initUrl,
      };
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        if (call.method != 'getLaunchSiteId') return null;
        final launch = pending;
        pending = null;
        return launch;
      });
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('launchPending')),
        (_) {},
      );
      await settleRealApp(tester);
    }

    setUp(() => ShortcutService.debugAppIntentsOverride = true);
    tearDown(() => ShortcutService.debugAppIntentsOverride = null);

    testWidgets('WEBSPACE-021 brings the list to the webspace of the site it '
        'opens', (tester) async {
      mail.openedFrom = travel.id;
      await start(tester);
      await openWebspace(tester, name: 'Personal');
      await openSiteFromDrawer(tester, name: 'Docs');

      await tapShortcut(tester, site: mail);

      expect(await savedWebspace(), travel.id);
    });

    testWidgets('WEBSPACE-021 brings the list back to the site it opens when '
        'that site is already on screen', (tester) async {
      await start(tester);
      await openWebspace(tester, name: 'Travel');
      await openSiteFromDrawer(tester, name: 'Mail');
      await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
      await settleRealApp(tester);
      await tester.tap(find.byKey(Key('webspace_pick_${personal.id}')));
      await settleRealApp(tester);
      expect(await savedWebspace(), personal.id);

      await tapShortcut(tester, site: mail);

      expect(await savedWebspace(), travel.id,
          reason: 'the shortcut shows Mail, so the list shows its webspace');
    });
  });
}

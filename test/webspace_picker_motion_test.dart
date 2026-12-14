// How the webspaces move in and out of the sidebar and the drawer
// (WEBSPACE-021): they drop down from the selector and fold back up into it,
// and the way back slides the sites in, in either design.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/site_sidebar.dart';
import 'package:webspace/widgets/webspace_picker.dart';

import 'helpers/localized.dart';
import 'helpers/real_app.dart';

Finder inSidebar(Finder matching) =>
    find.descendant(of: find.byType(SiteSidebar).first, matching: matching);

void main() {
  late WebViewModel docs, mail;
  late Webspace work;

  setUp(() {
    docs = WebViewModel(initUrl: 'https://docs.test', name: 'Docs');
    mail = WebViewModel(initUrl: 'https://mail.test', name: 'Mail');
    work = Webspace(name: 'Work', siteIds: [docs.siteId, mail.siteId]);
  });

  for (final legacy in [false, true]) {
    testWidgets('WEBSPACE-021 ${legacy ? 'legacy' : 'library'} design: the '
        'webspaces drop in over the sites and the way back slides them out',
        (tester) async {
      setViewSize(tester, size: const Size(1200, 900));
      await pumpRealApp(
        tester,
        sites: [docs, mail],
        webspaces: [work],
        prefs: {
          'legacyDesign': legacy,
          'siteNavigation': 'sidebar',
          'sidebarState': 'open',
        },
      );
      await openWebspace(tester, name: 'Work');
      await openSiteFromDrawer(tester, name: 'Docs');

      await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(WebspacePicker), findsOneWidget);
      expect(inSidebar(find.textContaining('Mail')), findsWidgets,
          reason: 'the sites are still leaving');
      await settleRealApp(tester);
      expect(inSidebar(find.textContaining('Mail')), findsNothing);

      await tester.tap(find.byKey(const Key('webspace_picker_back')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(WebspacePicker), findsOneWidget,
          reason: 'the webspaces are still sliding away');
      await settleRealApp(tester);
      expect(find.byType(WebspacePicker), findsNothing);
    });
  }

  for (final legacy in [false, true]) {
    for (final phone in [false, true]) {
      testWidgets('WEBSPACE-021 ${legacy ? 'legacy' : 'library'} design, '
          '${phone ? 'phone' : 'wide window'}: a swipe to the right goes '
          'back to the sites, a swipe to the left does not', (tester) async {
        setViewSize(tester,
            size: phone ? const Size(400, 800) : const Size(1200, 900));
        await pumpRealApp(
          tester,
          sites: [docs, mail],
          webspaces: [work],
          prefs: {
            'legacyDesign': legacy,
            'siteNavigation': 'sidebar',
            if (!phone) 'sidebarState': 'open',
          },
        );
        await openWebspace(tester, name: 'Work');
        await openSiteFromDrawer(tester, name: 'Docs');
        if (phone) {
          final expand = find.byTooltip('Expand the sidebar');
          if (expand.evaluate().isNotEmpty) {
            await tester.tap(expand.first);
          } else {
            await tester.dragFrom(const Offset(2, 400), const Offset(300, 0));
          }
          await settleRealApp(tester);
        }

        // On a phone the legacy design's sidebar is its drawer (TAB-036).
        await tester.tap(find.byTooltip('Choose webspace').hitTestable().first);
        await settleRealApp(tester);
        final picker = find.byType(WebspacePicker);
        expect(picker, findsOneWidget);
        final middle = tester.getCenter(picker);

        await tester.dragFrom(middle, const Offset(-30, 0));
        await settleRealApp(tester);
        expect(picker, findsOneWidget, reason: 'a short swipe left stays');

        await tester.dragFrom(middle, const Offset(20, 60));
        await settleRealApp(tester);
        expect(picker, findsOneWidget, reason: 'a scroll is not a swipe');

        await tester.dragFrom(middle, const Offset(160, 0));
        await settleRealApp(tester);
        expect(picker, findsNothing);
        expect(find.byTooltip('Choose webspace').hitTestable(), findsWidgets,
            reason: 'the sidebar is still open');
        expect(find.textContaining('Mail').hitTestable(), findsWidgets,
            reason: 'on its sites');
      });
    }
  }
}

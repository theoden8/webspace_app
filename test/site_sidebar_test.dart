import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/settings/navigation_choices.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/widgets/sidebar_top.dart';
import 'package:webspace/widgets/site_sidebar.dart';

import 'helpers/localized.dart';

void main() {
  testWidgets('TAB-036 the header is centred across the sidebar, under the '
      'buttons where the middle cannot hold it', (tester) async {
    Future<Rect> header(double width) async {
      await tester.pumpWidget(localizedApp(Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: 400,
            child: SiteSidebar(
              width: width,
              top: SidebarTop.stacked,
              header: const SizedBox(width: 72, height: 72, child: Text('Dev')),
              body: const SizedBox.shrink(),
              view: (style: SidebarStyle.squares, onChanged: (_) {}),
              onCollapse: () {},
              collapseTooltip: 'Collapse to the rail',
            ),
          ),
        ),
      )));
      return tester.getRect(find.text('Dev'));
    }

    final wide = await header(320);
    expect(wide.center.dx, closeTo(160, 1));
    expect(wide.top, lessThan(kMinInteractiveDimension),
        reason: 'beside the buttons, not under them');
    final narrow = await header(240);
    expect(narrow.center.dx, closeTo(120, 1));
    expect(narrow.top, greaterThanOrEqualTo(kMinInteractiveDimension),
        reason: 'the buttons\' corner would cover it');
  });

  testWidgets('TAB-034 the sidebar\'s own toggle switches squares and the tab '
      'tree', (tester) async {
    final picked = <SidebarStyle>[];
    Future<void> pump(SidebarStyle style) => tester.pumpWidget(localizedApp(
          Scaffold(
            body: SizedBox(
              height: 400,
              child: SiteSidebar(
                width: 260,
                top: SidebarTop.stacked,
                header: const Text('Dev'),
                body: const SizedBox.shrink(),
                view: (style: style, onChanged: picked.add),
                onCollapse: () {},
                collapseTooltip: 'Collapse to the rail',
              ),
            ),
          ),
        ));
    await pump(SidebarStyle.squares);
    await tester.tap(find.byTooltip('Tab tree'));
    await pump(SidebarStyle.tree);
    await tester.tap(find.byTooltip('Squares'));
    expect(picked, [SidebarStyle.tree, SidebarStyle.squares]);
  });

  testWidgets('TAB-033 with nothing to put it away, the sidebar shows no '
      'sidebar button', (tester) async {
    await tester.pumpWidget(localizedApp(Scaffold(
      body: SizedBox(
        height: 400,
        child: SiteSidebar(
          width: 260,
          top: SidebarTop.stacked,
          header: const Text('Dev'),
          body: const SizedBox.shrink(),
          view: (style: SidebarStyle.squares, onChanged: (_) {}),
          onCollapse: null,
          collapseTooltip: 'Put the sidebar away',
        ),
      ),
    )));
    expect(find.byType(SidebarIcon), findsNothing);
    expect(find.byTooltip('Tab tree'), findsOneWidget);
  });
}

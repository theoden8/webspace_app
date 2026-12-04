import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/back_swipe_exclusion.dart';
import 'package:webspace/widgets/sidebar_arrow_tab.dart';

import 'helpers/localized.dart';

void main() {
  final shownFace = find.descendant(
    of: find.byType(ArrowTabFace),
    matching: find.byType(Material),
  );

  Widget tab({required VoidCallback onTap, ValueChanged<double>? onPull}) =>
      localizedApp(
        Scaffold(
          body: Stack(
            children: [
              Positioned(
                left: 0,
                top: 100,
                child: SidebarArrowTab(
                  exclusion: BackSwipeExclusion(claims: false),
                  onTap: onTap,
                  onPull: onPull ?? (_) {},
                  onPullEnd: () {},
                  onMove: (_) {},
                  onMoveEnd: () {},
                ),
              ),
            ],
          ),
        ),
      );

  testWidgets('TAB-032 the arrow tab is grabbed by a finger-sized area '
      'around it, though it shows no larger', (tester) async {
    var taps = 0;
    await tester.pumpWidget(tab(onTap: () => taps++));
    final face = tester.getRect(shownFace);
    expect(face.size, const Size(18, 60), reason: 'the tab looks as it did');

    final reach = tester.getRect(find.byType(SidebarArrowTab));
    expect(reach.width, greaterThanOrEqualTo(kMinInteractiveDimension * 0.8));
    expect(reach.height, greaterThan(face.height));

    await tester.tapAt(Offset(face.right + 16, face.center.dy));
    await tester.tapAt(Offset(face.left + 4, face.top - 6));
    await tester.tapAt(Offset(face.left + 4, face.bottom + 6));
    expect(taps, 3, reason: 'a finger just beside the tab still takes it');

    await tester.tapAt(Offset(reach.right + 4, face.center.dy));
    expect(taps, 3, reason: 'the page beyond the reach is the page\'s');
  });

  testWidgets('TAB-032 a drag started beside the arrow tab pulls the sidebar', (
    tester,
  ) async {
    double? pulled;
    await tester.pumpWidget(tab(onTap: () {}, onPull: (dx) => pulled = dx));
    final face = tester.getRect(shownFace);
    final drag = await tester.startGesture(
      Offset(face.right + 14, face.center.dy),
    );
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    await drag.moveBy(const Offset(20, 0));
    await tester.pump();
    await drag.up();
    expect(pulled, isNotNull);
  });
}

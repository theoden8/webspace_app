import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/widgets/drawer_grid.dart';

void main() {
  Future<DrawerGrid> gridOf(WidgetTester tester,
      {required int count,
      required double height,
      double width = 300,
      DrawerEntry entry = DrawerEntry.site}) async {
    late DrawerGrid grid;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      grid = DrawerGrid.of(
        context,
        count: count,
        width: width,
        height: height,
        entry: entry,
      );
      return const SizedBox.shrink();
    })));
    return grid;
  }

  double tall(int rows) => DrawerGrid.padding.vertical + rows * 88 + (rows - 1) * 4;

  testWidgets('WEBSPACE-021 the drawer takes the fewest columns its entries '
      'fit in: one, then two, three, four, and past four it scrolls',
      (tester) async {
    expect((await gridOf(tester, count: 5, height: tall(5))).columns, 1);
    expect((await gridOf(tester, count: 5, height: tall(5) - 1)).columns, 2);
    expect((await gridOf(tester, count: 5, height: tall(3))).columns, 2);
    expect((await gridOf(tester, count: 5, height: tall(3) - 1)).columns, 3);
    expect((await gridOf(tester, count: 5, height: tall(2))).columns, 3);
    expect((await gridOf(tester, count: 5, height: tall(2) - 1)).columns, 4,
        reason: 'one row fits: four across, the rest scrolls');
    expect((await gridOf(tester, count: 20, height: tall(2))).columns, 4);
  });

  testWidgets('WEBSPACE-023 webspaces packed into wide columns are rows no '
      'taller than a row', (tester) async {
    final packed = await gridOf(tester,
        count: 11,
        height: tall(4),
        width: 600,
        entry: DrawerEntry.webspace);
    expect(packed.columns, 2);
    expect(packed.extent, lessThan(60),
        reason: 'a row keeps no room for a tile under its glyph');
    final narrow = await gridOf(tester,
        count: 11, height: tall(2), width: 300, entry: DrawerEntry.webspace);
    expect(narrow.extent, 88,
        reason: 'columns too narrow for a row keep tiles');
    final fits = await gridOf(tester,
        count: 5, height: tall(5), width: 600, entry: DrawerEntry.webspace);
    expect((fits.columns, fits.extent), (1, 88));
    final sites = await gridOf(tester, count: 11, height: tall(4), width: 600);
    expect(sites.extent, 88, reason: "a site's grants wrap in its row");
  });
}

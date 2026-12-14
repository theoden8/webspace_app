import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/widgets/drawer_grid.dart';

void main() {
  Future<DrawerGrid> gridOf(WidgetTester tester,
      {required int count, required double height}) async {
    late DrawerGrid grid;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      grid = DrawerGrid.of(context, count: count, height: height);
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
}

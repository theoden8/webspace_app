import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/controllers/back_gesture_controller.dart';
import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/services/webview_controller.dart';

import 'helpers/fake_webview_controller.dart';

class _Page implements BackGestureHost, SurfaceHost {
  _Page(this.shownController);

  @override
  final WebViewController? shownController;

  int tabStarts = 0;
  int menusOpened = 0;

  @override
  bool get mounted => true;
  @override
  bool get kioskLocked => false;
  @override
  bool get drawerOpen => false;
  @override
  bool get navigationIsDrawer => true;
  @override
  bool get navigationShown => false;
  @override
  void closeDrawer() {}
  @override
  void rebuild() {}

  @override
  Future<bool> backAtTabStart() async {
    tabStarts++;
    return true;
  }

  @override
  Future<void> openNavigationMenu() async => menusOpened++;
}

/// The menu's Back and its key take the gesture's step through the page's
/// history (NAV-002), and at its start the tab's way back: a tab a link
/// opened in another of the user's sites closes and hands back to the tab it
/// came from (TAB-007), as system back does. Before, they walked history
/// only, so on iOS, where no system back reaches the page, nothing returned
/// from such a tab but the Tabs sheet.
void main() {
  late FakeWebViewController view;
  late _Page page;
  late BackGestureController back;

  setUp(() {
    view = FakeWebViewController()
      ..pages = ['https://b.test/', 'https://b.test/next'];
    page = _Page(view);
    back = BackGestureController(
        host: page,
        surface: SurfaceRepaintController(page,
            repaints: false, traceSuffix: ''));
  });

  test('TAB-007: Back walks the page first, then spends itself on the tab',
      () async {
    await back.goBackIfPossible();
    expect(view.pages, ['https://b.test/']);
    expect(page.tabStarts, 0, reason: 'the page had history');

    await back.goBackIfPossible();
    expect(page.tabStarts, 1, reason: 'at its start the tab hands back');
    expect(page.menusOpened, 0, reason: 'the drawer is the gesture\'s alone');
  });

  test('NAV-002: a canGoBack() that misses pushState entries does not close '
      'the tab', () async {
    view.canGoBackAnswer = false;
    await back.goBackIfPossible();
    expect(view.pages, ['https://b.test/']);
    expect(page.tabStarts, 0);
  });
}

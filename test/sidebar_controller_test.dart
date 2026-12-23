// The sidebar's state, one for the app: what each control asks of it.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:webspace/controllers/sidebar_controller.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/site_navigation.dart';

void main() {
  late SidebarController sidebar;
  late int folds;

  setUp(() async {
    isDemoMode = false;
    SharedPreferences.setMockInitialValues({});
    AppPref.loadAll(await SharedPreferences.getInstance());
    folds = 0;
    sidebar = SidebarController(onFold: () => folds++);
  });

  test('starts hidden, as a new install does (TAB-030)', () {
    expect(sidebar.state, SidebarState.hidden);
  });

  test('restore returns to the rail it was hidden from', () {
    sidebar
      ..collapse()
      ..hide()
      ..restore(drawer: false, rail: true);
    expect(sidebar.state, SidebarState.collapsed);
  });

  test('openFully ignores the rail it was hidden from', () {
    sidebar
      ..collapse()
      ..hide()
      ..openFully(wide: true);
    expect(sidebar.state, SidebarState.open);
  });

  test('restore with nothing to restore opens it', () {
    sidebar.restore(drawer: false, rail: true);
    expect(sidebar.state, SidebarState.open);
  });

  test('TAB-033 where no rail docks, the arrow tab brings the drawer, '
      'leaving the state', () {
    sidebar
      ..collapse()
      ..restore(drawer: true, rail: false);
    expect((sidebar.state, sidebar.drawerShown),
        (SidebarState.collapsed, true));
    sidebar
      ..closeDrawer()
      ..hide()
      ..restore(drawer: true, rail: false);
    expect((sidebar.state, sidebar.drawerShown),
        (SidebarState.collapsed, true));
  });

  test('cycle goes open, collapsed, hidden, open (TAB-032)', () {
    sidebar.openFully(wide: true);
    final seen = [
      for (var i = 0; i < 3; i++) (sidebar..cycle(rail: true)).state,
    ];
    expect(seen,
        [SidebarState.collapsed, SidebarState.hidden, SidebarState.open]);
  });

  test('TAB-033 where a wide window docks no rail (an iPad held sideways '
      'with no pointer), the arrow tab opens a sidebar left collapsed', () {
    sidebar
      ..settle(SidebarState.collapsed, wide: true)
      ..restore(drawer: false, rail: false);
    expect((sidebar.state, sidebar.drawerShown), (SidebarState.open, false));
    sidebar
      ..collapse()
      ..hide()
      ..restore(drawer: false, rail: false);
    expect(sidebar.state, SidebarState.open,
        reason: 'hidden from the rail, it comes back open where none docks');
  });

  test('TAB-033 where no rail docks, cycle goes open, hidden, open', () {
    sidebar.openFully(wide: true);
    final seen = [
      for (var i = 0; i < 2; i++) (sidebar..cycle(rail: false)).state,
    ];
    expect(seen, [SidebarState.hidden, SidebarState.open]);
  });

  test('on a phone expand shows the drawer and leaves the state (TAB-033)',
      () {
    sidebar
      ..collapse()
      ..expand(wide: false);
    expect((sidebar.state, sidebar.drawerShown),
        (SidebarState.collapsed, true));
    sidebar.closeDrawer();
    expect((sidebar.state, sidebar.drawerShown),
        (SidebarState.collapsed, false));
  });

  test('hiding closes the drawer; a wide expand opens it in place', () {
    sidebar
      ..expand(wide: false)
      ..hide();
    expect(sidebar.drawerShown, isFalse);
    sidebar.expand(wide: true);
    expect((sidebar.state, sidebar.drawerShown), (SidebarState.open, false));
  });

  test('settle lands where a drag let go, and is persisted', () async {
    sidebar.settle(SidebarState.collapsed, wide: true);
    expect(sidebar.state, SidebarState.collapsed);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.get(AppPref.sidebarState.key), 'collapsed');
  });

  test('the open sidebar folding to the rail or away is reported once '
      '(WEBSPACE-021)', () {
    sidebar.expand(wide: true);
    expect(folds, 0);
    sidebar.collapse();
    expect(folds, 1);
    sidebar
      ..hide()
      ..restore(drawer: false, rail: true)
      ..settle(SidebarState.collapsed, wide: true);
    expect(folds, 1);
    sidebar
      ..openFully(wide: true)
      ..cycle(rail: true);
    expect((sidebar.state, folds), (SidebarState.collapsed, 2));
  });
}

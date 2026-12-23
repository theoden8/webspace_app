// Which navigation surfaces show, decided once from the settings and the
// page's state: the tables of the site navigation design, row by row.

import 'package:flutter_test/flutter_test.dart';

import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/settings/navigation_choices.dart';

NavigationSurfaces surfaces({
  SiteNavigation navigation = SiteNavigation.sidebar,
  bool fullscreen = false,
  SidebarState sidebar = SidebarState.open,
  bool drawerShown = false,
  bool wide = true,
  bool kioskLocked = false,
  bool siteOnScreen = true,
  bool legacyWebspace = false,
  bool revealed = false,
  bool narrowRail = true,
  bool wideRail = true,
  bool stripHidden = false,
  bool adding = false,
}) =>
    navigationSurfaces((
      navigation: navigation,
      fullscreen: fullscreen,
      sidebar: sidebar,
      drawerShown: drawerShown,
      wide: wide,
      kioskLocked: kioskLocked,
      siteOnScreen: siteOnScreen,
      legacyWebspace: legacyWebspace,
      narrowRail: narrowRail,
      wideRail: wideRail,
      stripHidden: stripHidden,
      revealed: revealed,
      adding: adding,
    ));

const NavigationSurfaces nothing = (
  strip: false,
  dock: SidebarDock.none,
  float: SidebarFloat.none,
  arrowTab: false,
  closeTab: false,
  tabCountButton: false,
  stripButton: false,
);

void main() {
  group('site strip', () {
    test('TAB-030 out of full screen the strip shows, with the tab count', () {
      final s = surfaces(navigation: SiteNavigation.strip);
      expect(s.strip, isTrue);
      expect(s.tabCountButton, isTrue);
      expect(s.stripButton, isFalse);
      expect(s.dock, SidebarDock.none);
    });

    test('full screen leaves its button until it reveals it', () {
      final hidden =
          surfaces(navigation: SiteNavigation.strip, fullscreen: true);
      expect((hidden.strip, hidden.stripButton), (false, true));
      final shown = surfaces(
          navigation: SiteNavigation.strip,
          fullscreen: true,
          revealed: true);
      expect((shown.strip, shown.stripButton), (true, false));
    });

    test('TAB-038 hidden, the strip leaves its button over the page', () {
      final s = surfaces(navigation: SiteNavigation.strip, stripHidden: true);
      expect((s.strip, s.stripButton, s.tabCountButton), (false, true, true));
    });

    test('FS-007 full screen leaves the strip\'s button, whatever the strip '
        'was out of it', () {
      for (final stripHidden in [false, true]) {
        final s = surfaces(
            navigation: SiteNavigation.strip,
            fullscreen: true,
            stripHidden: stripHidden);
        expect((s.strip, s.stripButton), (false, true));
      }
    });
  });

  group('sidebar, wide window', () {
    test('TAB-030 open docks the full sidebar beside the tab count', () {
      final s = surfaces();
      expect(s.dock, SidebarDock.full);
      expect(s.float, SidebarFloat.none);
      expect((s.arrowTab, s.tabCountButton, s.strip), (false, true, false));
    });

    test('collapsed docks the rail, with no arrow tab', () {
      final s = surfaces(sidebar: SidebarState.collapsed);
      expect(s.dock, SidebarDock.rail);
      expect(s.arrowTab, isFalse);
    });

    test('hidden shows the arrow tab, its one way back', () {
      final s = surfaces(sidebar: SidebarState.hidden);
      expect(s.dock, SidebarDock.none);
      expect((s.arrowTab, s.strip), (true, false));
    });

    test('TAB-033 with a pointer, the docked sidebar has no close tab: its '
        'collapse button and the rail put it away', () {
      expect(surfaces().closeTab, isFalse);
    });
  });

  group('sidebar, wide window driven by touch alone (an iPad held sideways)',
      () {
    test('TAB-033 turning a tablet upright, or unplugging its mouse, takes '
        'the rail away and the arrow tab stands for it; turning back, or '
        'plugging it in, brings the rail back: the saved state never moves',
        () {
      // A tablet: no rail held upright (railOnNarrow), a rail sideways while
      // a mouse is connected (railOnWide).
      NavigationSurfaces tablet({required bool upright, required bool mouse}) =>
          surfaces(
            sidebar: SidebarState.collapsed,
            wide: !upright,
            narrowRail: railOnNarrow(desktop: false),
            wideRail: railOnWide(desktop: false, pointer: mouse),
          );
      final rail = (SidebarDock.rail, false);
      final arrow = (SidebarDock.none, true);
      for (final (upright, mouse, shown) in [
        (false, true, rail),
        (true, true, arrow),
        (false, true, rail),
        (false, false, arrow),
        (false, true, rail),
      ]) {
        final s = tablet(upright: upright, mouse: mouse);
        expect((s.dock, s.arrowTab), shown,
            reason: 'upright: $upright, mouse: $mouse');
      }
    });

    test('TAB-033 open docks the full sidebar with a close tab on its edge',
        () {
      final s = surfaces(wideRail: false);
      expect((s.dock, s.float), (SidebarDock.full, SidebarFloat.none));
      expect((s.closeTab, s.arrowTab), (true, false));
    });

    test('TAB-033 no rail: collapsed shows what hidden does, the arrow tab',
        () {
      for (final state in [SidebarState.collapsed, SidebarState.hidden]) {
        final s = surfaces(wideRail: false, sidebar: state);
        expect((s.dock, s.float, s.arrowTab, s.closeTab),
            (SidebarDock.none, SidebarFloat.none, true, false),
            reason: state.name);
      }
    });

    test('TAB-033 the close tab is no way back in full screen or a kiosk',
        () {
      expect(surfaces(wideRail: false, fullscreen: true).closeTab, isFalse);
      expect(surfaces(wideRail: false, kioskLocked: true).closeTab, isFalse);
    });
  });

  group('sidebar, phone', () {
    test('open is the rail; the drawer shows over the page only when '
        'opened (TAB-033)', () {
      expect(surfaces(wide: false).float, SidebarFloat.none);
      final s = surfaces(wide: false, drawerShown: true);
      expect((s.dock, s.float), (SidebarDock.rail, SidebarFloat.drawer));
      expect(s.arrowTab, isFalse);
    });

    test('collapsed is the rail alone', () {
      final s = surfaces(wide: false, sidebar: SidebarState.collapsed);
      expect((s.dock, s.float, s.arrowTab),
          (SidebarDock.rail, SidebarFloat.none, false));
    });

    test('hidden shows the arrow tab, its one way back', () {
      final s = surfaces(wide: false, sidebar: SidebarState.hidden);
      expect((s.dock, s.arrowTab), (SidebarDock.none, true));
    });
  });

  group('legacy design', () {
    test('TAB-036 a hidden sidebar keeps its arrow tab over a site, as in '
        'the library, so it never turns back into the drawer', () {
      for (final (wide, narrowRail) in [(true, true), (false, true), (false, false)]) {
        final s = surfaces(
            sidebar: SidebarState.hidden,
            wide: wide,
            narrowRail: narrowRail,
            legacyWebspace: true);
        expect((s.dock, s.float, s.arrowTab),
            (SidebarDock.none, SidebarFloat.none, true),
            reason: 'wide: $wide, rail: $narrowRail');
        expect(
            surfaces(
                    sidebar: SidebarState.hidden,
                    wide: wide,
                    narrowRail: narrowRail,
                    siteOnScreen: false,
                    legacyWebspace: true)
                .arrowTab,
            isFalse,
            reason: 'the webspace list opens it by a picked webspace');
      }
      expect(sidebarReplacesDrawer(navigation: SiteNavigation.sidebar), isTrue,
          reason: 'hidden too');
      expect(
          sidebarReplacesDrawer(navigation: SiteNavigation.strip),
          isFalse);
    });
  });

  group('sidebar, phone', () {
    test('TAB-033 no phone or tablet docks a rail held upright, iOS or '
        'Android, a mouse connected or not', () {
      expect(railOnNarrow(desktop: false), isFalse);
    });

    test('TAB-033 a drawer over the page with no rail beneath it carries no '
        'button to put it away; the scrim, a swipe and Back do', () {
      expect(sidebarPutAwayButton(place: SidebarPlace.over, narrowRail: false),
          isFalse);
      expect(sidebarPutAwayButton(place: SidebarPlace.over, narrowRail: true),
          isTrue, reason: 'a mouse drops it back into its rail');
      expect(
          sidebarPutAwayButton(place: SidebarPlace.docked, narrowRail: false),
          isTrue,
          reason: 'docked, it collapses to the rail');
    });

    test('TAB-037 the sidebar a hover opens beside the rail carries no button '
        'to put it away: the rail has its own', () {
      for (final narrowRail in [false, true]) {
        expect(
            sidebarPutAwayButton(
                place: SidebarPlace.besideRail, narrowRail: narrowRail),
            isFalse);
      }
    });

    test('TAB-033 a narrow window docks the rail on a desktop alone, where a '
        'window is made narrow', () {
      expect(railOnNarrow(desktop: true), isTrue);
    });

    test('TAB-033 with no rail on a narrow window the arrow tab stands for it, '
        'and the drawer comes over the page', () {
      for (final state in SidebarState.values) {
        final closed =
            surfaces(wide: false, narrowRail: false, sidebar: state);
        expect((closed.dock, closed.float, closed.arrowTab),
            (SidebarDock.none, SidebarFloat.none, true),
            reason: state.name);
      }
      final open =
          surfaces(wide: false, narrowRail: false, drawerShown: true);
      expect((open.dock, open.float, open.arrowTab),
          (SidebarDock.none, SidebarFloat.drawer, false));
      expect(surfaces(narrowRail: false).dock, SidebarDock.full,
          reason: 'a wide window docks it as ever');
    });
  });

  group('sidebar, adding a site', () {
    test('EDIT-014 on a phone the rail docks beside the add-site line '
        'whatever the sidebar\'s state, and only while it is open', () {
      for (final state in SidebarState.values) {
        final adding = surfaces(wide: false, sidebar: state, adding: true);
        expect((adding.dock, adding.float, adding.arrowTab),
            (SidebarDock.rail, SidebarFloat.none, false),
            reason: state.name);
      }
      final closed = surfaces(wide: false, sidebar: SidebarState.hidden);
      expect((closed.dock, closed.arrowTab), (SidebarDock.none, true),
          reason: 'the line closed, a hidden sidebar is hidden again');
      final expanded = surfaces(wide: false, drawerShown: true, adding: true);
      expect(expanded.float, SidebarFloat.drawer,
          reason: 'the rail still expands to the drawer');
    });

    test('EDIT-014, TAB-033 where touch alone drives a phone or an iPad '
        'held upright, the line docks no rail, so no drawer opens over one',
        () {
      for (final state in SidebarState.values) {
        for (final drawerShown in [false, true]) {
          expect(
              surfaces(
                  wide: false,
                  narrowRail: false,
                  sidebar: state,
                  drawerShown: drawerShown,
                  adding: true),
              surfaces(
                  wide: false,
                  narrowRail: false,
                  sidebar: state,
                  drawerShown: drawerShown),
              reason: '${state.name}, drawer: $drawerShown');
        }
      }
    });

    test('EDIT-014 a wide window\'s sidebar stays as it was while adding',
        () {
      for (final state in SidebarState.values) {
        expect(surfaces(sidebar: state, adding: true),
            surfaces(sidebar: state));
      }
    });
  });

  group('sidebar, full screen', () {
    test('it goes away behind the arrow tab', () {
      final s = surfaces(fullscreen: true);
      expect((s.dock, s.float, s.arrowTab),
          (SidebarDock.none, SidebarFloat.none, true));
    });

    test('revealed, it shows over the page: an overlay wide, a drawer on a '
        'phone', () {
      final wide = surfaces(fullscreen: true, revealed: true);
      expect((wide.float, wide.arrowTab), (SidebarFloat.overlay, false));
      final phone = surfaces(wide: false, fullscreen: true, revealed: true);
      expect((phone.float, phone.arrowTab), (SidebarFloat.drawer, false));
    });

    test('FS-007 every state out of full screen leaves the arrow tab in it',
        () {
      for (final state in SidebarState.values) {
        final s = surfaces(fullscreen: true, sidebar: state);
        expect((s.dock, s.arrowTab), (SidebarDock.none, true),
            reason: state.name);
      }
    });
  });

  test('no site on screen or a locked kiosk shows nothing (TAB-030)', () {
    for (final navigation in SiteNavigation.values) {
      expect(surfaces(navigation: navigation, siteOnScreen: false), nothing,
          reason: '${navigation.name}, no site');
      expect(surfaces(navigation: navigation, kioskLocked: true), nothing,
          reason: '${navigation.name}, kiosk');
    }
  });

  group('settleSidebar', () {
    test('lets go at the nearest of hidden, the rail and open', () {
      expect(settleSidebar(visible: 10, width: 260, rail: 60), SidebarState.hidden);
      expect(settleSidebar(visible: 50, width: 260, rail: 60), SidebarState.collapsed);
      expect(settleSidebar(visible: 200, width: 260, rail: 60), SidebarState.open);
    });

    test('TAB-033 where no rail docks, a let-go settles hidden or open, '
        'never at a rail that is not there', () {
      expect(settleSidebar(visible: 60, width: 260, rail: null),
          SidebarState.hidden);
      expect(settleSidebar(visible: 140, width: 260, rail: null),
          SidebarState.open);
    });
  });

  test('the legacy design lists a picked webspace in its sidebar with no '
      'site on screen, as its drawer did; nothing else shows there', () {
    final listed = surfaces(siteOnScreen: false, legacyWebspace: true);
    expect(listed.dock, SidebarDock.full);
    for (final navigation in [SiteNavigation.strip]) {
      expect(
          surfaces(
              navigation: navigation,
              siteOnScreen: false,
              legacyWebspace: true),
          nothing,
          reason: navigation.name);
    }
    expect(
        surfaces(
            siteOnScreen: false, legacyWebspace: true, kioskLocked: true),
        nothing);
  });

  test('TAB-036 on a phone the legacy design\'s webspace list shows no arrow '
      'tab: picking a webspace opens the sidebar there, as it did the drawer',
      () {
    for (final sidebar in [SidebarState.open, SidebarState.collapsed]) {
      final listed = surfaces(
        sidebar: sidebar,
        wide: false,
        narrowRail: false,
        siteOnScreen: false,
        legacyWebspace: true,
      );
      expect(listed.arrowTab, isFalse, reason: sidebar.name);
      expect(
        surfaces(
          sidebar: sidebar,
          wide: false,
          narrowRail: false,
          drawerShown: true,
          siteOnScreen: false,
          legacyWebspace: true,
        ).float,
        SidebarFloat.drawer,
        reason: 'a picked webspace still opens it',
      );
      expect(
        surfaces(
          sidebar: sidebar,
          wide: false,
          narrowRail: false,
          legacyWebspace: true,
        ).arrowTab,
        isTrue,
        reason: 'over a site the tab brings it back',
      );
    }
  });

  test('NAV-009: the back gesture opens a drawer it may escalate from only in '
      'the legacy design, and with the sidebar only on a phone', () {
    for (final navigation in SiteNavigation.values) {
      for (final wide in [true, false]) {
        expect(
            backOpensDrawer(
                libraryDesign: true, navigation: navigation, wide: wide),
            isFalse,
            reason: 'the library: Back goes to the webspaces');
        expect(
            backOpensDrawer(
                libraryDesign: false, navigation: navigation, wide: wide),
            navigation != SiteNavigation.sidebar || !wide,
            reason: '${navigation.name}, wide: $wide');
      }
    }
  });

  test('TAB-036: the legacy design\'s docked open sidebar is the menu Back '
      'would open; the library\'s, the rail and a drawer are not', () {
    expect(backMenuShown(libraryDesign: false, dock: SidebarDock.full), isTrue);
    expect(backMenuShown(libraryDesign: true, dock: SidebarDock.full), isFalse);
    expect(backMenuShown(libraryDesign: false, dock: SidebarDock.rail), isFalse);
    expect(backMenuShown(libraryDesign: false, dock: SidebarDock.none), isFalse);
  });

  test('NAV-001, TAB-033: on iOS a docked sidebar takes the screen edge from '
      'the webview, so its edge swipe is the page\'s back swipe', () {
    for (final dock in SidebarDock.values) {
      expect(edgeSwipeGoesBack(screenEdgeBack: true, dock: dock),
          dock != SidebarDock.none,
          reason: dock.name);
      expect(edgeSwipeGoesBack(screenEdgeBack: false, dock: dock), isFalse,
          reason: 'where the system takes the edge itself, ${dock.name}');
    }
  });
}

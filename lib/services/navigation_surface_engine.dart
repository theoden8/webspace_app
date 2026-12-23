import 'package:webspace/settings/navigation_choices.dart';

/// What the page knows when it decides which navigation surfaces show.
typedef NavigationQuery = ({
  SiteNavigation navigation,
  bool fullscreen,
  SidebarState sidebar,
  // A phone's drawer is open over the page.
  bool drawerShown,
  bool wide,
  bool kioskLocked,
  bool siteOnScreen,
  // The legacy design has a webspace picked, whose sites its sidebar lists
  // as its drawer did, with a site on screen or not.
  bool legacyWebspace,
  // The full-screen control has shown its strip or sidebar.
  bool revealed,
  // A narrow window docks the rail ([railOnNarrow]).
  bool narrowRail,
  // A wide window docks the rail ([railOnWide]).
  bool wideRail,
  // The site strip is hidden behind its button (TAB-038).
  bool stripHidden,
  // The add-site line is open in the page's bottom slot (EDIT-014).
  bool adding,
});

/// Whether the sidebar takes the legacy design's drawer's place: whenever
/// it is in use, hidden behind its arrow tab too (TAB-036). The library
/// design has no drawer.
bool sidebarReplacesDrawer({required SiteNavigation navigation}) =>
    navigation == SiteNavigation.sidebar;

/// Whether a narrow window docks the rail beside the page: only where a
/// pointer or a remote drives the app. Not where the webview's back swipe
/// answers only at the screen's edge ([screenEdgeBack], iOS), which a docked
/// rail would take from it, nor on a phone or tablet driven by touch alone
/// ([touchOnly], [touchOnlyAndroid]), whose page keeps the window's width
/// (TAB-033). There the arrow tab stands for the rail.
bool railOnNarrow({required bool screenEdgeBack, required bool touchOnly}) =>
    !screenEdgeBack && !touchOnly;

/// Whether a wide window docks the rail beside the page: only where a
/// pointer can rest on it, a desktop or a mouse or trackpad connected; on an
/// iPad or an Android tablet or TV driven by touch or a remote the sidebar
/// is docked open or hidden behind the arrow tab (TAB-033).
bool railOnWide({required bool desktop, required bool pointer}) =>
    desktop || pointer;

/// Where the open sidebar stands: docked beside the page, over the page, or
/// over the page beside the rail a pointer rests on (TAB-037).
enum SidebarPlace {
  docked,
  over,
  besideRail;

  bool get floating => this != docked;
}

/// Whether the open sidebar carries the button that puts it away: not on a
/// drawer over the page with no rail beneath it (an iPhone, a touch-only
/// Android phone), where a tap on the scrim, a swipe or Back puts it away,
/// nor beside the rail, whose own button stands next to it (TAB-037).
bool sidebarPutAwayButton({
  required SidebarPlace place,
  required bool narrowRail,
}) => switch (place) {
  SidebarPlace.docked => true,
  SidebarPlace.over => narrowRail,
  SidebarPlace.besideRail => false,
};

/// Whether an Android device is a phone or tablet driven by touch alone: no
/// remote drives it, as one does a TV (NAV-016), and no pointer is connected,
/// as a desktop window's mouse or trackpad is (NAV-019).
bool touchOnlyAndroid({
  required bool android,
  required bool remote,
  required bool pointer,
}) =>
    android && !remote && !pointer;

/// Whether a window this wide docks the sidebar beside the page; a
/// narrower one is a phone's, where open is a drawer over the page (the
/// width Material's expanded windows start at).
bool isWideNavigation(double width) => width >= 840;

/// What the sidebar docks beside the page.
enum SidebarDock { none, rail, full }

/// What the sidebar floats over the page: the phone's drawer, or the
/// full-screen sidebar a control revealed.
enum SidebarFloat { none, drawer, overlay }

/// Every navigation surface, on or off.
typedef NavigationSurfaces = ({
  bool strip,
  SidebarDock dock,
  SidebarFloat float,
  bool arrowTab,
  // The tab on the docked sidebar's edge that puts it away, where no rail
  // docks to put it away to (TAB-033).
  bool closeTab,
  bool tabCountButton,
  bool stripButton,
});

const NavigationSurfaces _none = (
  strip: false,
  dock: SidebarDock.none,
  float: SidebarFloat.none,
  arrowTab: false,
  closeTab: false,
  tabCountButton: false,
  stripButton: false,
);

/// The one decision of which navigation surfaces show (the site navigation
/// design's tables): a locked kiosk and a page with no site on screen show
/// none, but for the legacy design's sidebar; otherwise the chosen
/// navigation, as full screen leaves it.
NavigationSurfaces navigationSurfaces(NavigationQuery q) {
  if (q.kioskLocked) return _none;
  if (!q.siteOnScreen &&
      !(q.legacyWebspace && q.navigation == SiteNavigation.sidebar)) {
    return _none;
  }
  return switch (q.navigation) {
    SiteNavigation.strip => _strip(q),
    SiteNavigation.sidebar => _sidebar(q),
  };
}

/// The strip docked at its edge, or hidden behind its button; in full
/// screen, its button until it reveals the strip (FS-007).
NavigationSurfaces _strip(NavigationQuery q) {
  final (strip, button) = !q.fullscreen
      ? (!q.stripHidden, q.stripHidden)
      : (q.revealed, !q.revealed);
  return (
    strip: strip,
    dock: SidebarDock.none,
    float: SidebarFloat.none,
    arrowTab: false,
    closeTab: false,
    tabCountButton: !q.fullscreen,
    stripButton: button,
  );
}

NavigationSurfaces _sidebar(NavigationQuery q) {
  // Full screen leaves the arrow tab until it reveals the sidebar (FS-007).
  if (q.fullscreen) {
    return (
      strip: false,
      dock: SidebarDock.none,
      float: !q.revealed
          ? SidebarFloat.none
          : (q.wide ? SidebarFloat.overlay : SidebarFloat.drawer),
      arrowTab: !q.revealed,
      closeTab: false,
      tabCountButton: false,
      stripButton: false,
    );
  }
  // A phone's line takes the bottom slot and the rail docks beside it while
  // it is open, whatever the sidebar's state, where a narrow window docks a
  // rail at all (TAB-033); a wide window's sidebar covers no part of the
  // line, so it stays as it was (EDIT-014).
  if (q.adding && !q.wide && q.narrowRail) {
    return (
      strip: false,
      dock: SidebarDock.rail,
      float: q.drawerShown ? SidebarFloat.drawer : SidebarFloat.none,
      arrowTab: false,
      closeTab: false,
      tabCountButton: true,
      stripButton: false,
    );
  }
  if (!q.wide && !q.narrowRail) {
    return (
      strip: false,
      dock: SidebarDock.none,
      float: q.drawerShown ? SidebarFloat.drawer : SidebarFloat.none,
      // The legacy design's webspace list opens it by a picked webspace.
      arrowTab: !q.drawerShown && q.siteOnScreen,
      closeTab: false,
      tabCountButton: true,
      stripButton: false,
    );
  }
  final (dock, float) = switch ((q.sidebar, q.wide)) {
    (SidebarState.open, true) => (SidebarDock.full, SidebarFloat.none),
    (SidebarState.collapsed, true) => (
        q.wideRail ? SidebarDock.rail : SidebarDock.none,
        SidebarFloat.none,
      ),
    (SidebarState.open || SidebarState.collapsed, false) => (
        SidebarDock.rail,
        q.drawerShown ? SidebarFloat.drawer : SidebarFloat.none,
      ),
    (SidebarState.hidden, _) => (SidebarDock.none, SidebarFloat.none),
  };
  return (
    strip: false,
    dock: dock,
    float: float,
    arrowTab: dock == SidebarDock.none && q.siteOnScreen,
    closeTab: dock == SidebarDock.full && q.wide && !q.wideRail &&
        q.siteOnScreen,
    tabCountButton: true,
    stripButton: false,
  );
}

/// Where a drag of the sidebar's edge lets go: the nearest of hidden (0),
/// the rail ([rail]) and open ([width]).
SidebarState settleSidebar({
  required double visible,
  required double width,
  required double rail,
}) {
  final stops = [
    (0.0, SidebarState.hidden),
    (rail, SidebarState.collapsed),
    (width, SidebarState.open),
  ];
  var best = stops.first;
  for (final stop in stops) {
    if ((stop.$1 - visible).abs() < (best.$1 - visible).abs()) best = stop;
  }
  return best.$2;
}

/// Whether the back gesture's navigation (NAV-009) opens a drawer over the
/// page, which the next gesture may escalate from: the legacy design's
/// drawer, or its sidebar's drawer on a phone. The library's goes to the
/// webspaces, and a docked sidebar is no drawer.
bool backOpensDrawer({
  required bool libraryDesign,
  required SiteNavigation navigation,
  required bool wide,
}) =>
    !libraryDesign && (navigation != SiteNavigation.sidebar || !wide);

/// Whether the menu the back gesture would open (NAV-009) is already on
/// screen beside the page: the legacy design's sidebar docked open, which
/// Back then leaves the app from as from a drawer it opened (TAB-036).
bool backMenuShown({required bool libraryDesign, required SidebarDock dock}) =>
    !libraryDesign && dock == SidebarDock.full;

/// Whether a right swipe from the screen's edge over the docked sidebar is
/// the page's back swipe: where the webview's own back swipe answers only at
/// the screen's edge ([screenEdgeBack], Apple's), a docked sidebar takes that
/// edge from it (NAV-001).
bool edgeSwipeGoesBack({
  required bool screenEdgeBack,
  required SidebarDock dock,
}) =>
    screenEdgeBack && dock != SidebarDock.none;

/// Whether Expand rail on hover is offered: only where a pointer can rest on
/// the rail, a desktop or a device with a mouse or trackpad connected
/// (APPSET-005).
bool railHoverOffered({required bool desktop, required bool pointer}) =>
    railOnWide(desktop: desktop, pointer: pointer);

// Which navigation surfaces show is one pure decision over a finite input
// (navigationSurfaces), so every input is checked, not rows picked by hand:
// each rule below must hold for all of them. A model checker has nothing to
// add to a function with no awaits; this is its whole state space. Each rule
// is caught breaking by a planted mistake, kept below as its proof.

import 'package:flutter_test/flutter_test.dart';

import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/settings/navigation_choices.dart';

typedef Decide = NavigationSurfaces Function(NavigationQuery q);

/// Every query the page can ask: each enum by its values, each bool both ways.
Iterable<NavigationQuery> everyQuery() sync* {
  const flags = 9;
  for (final navigation in SiteNavigation.values) {
    for (final sidebar in SidebarState.values) {
      for (final fullscreen in [false, true]) {
        for (var bits = 0; bits < 1 << flags; bits++) {
          bool bit(int i) => bits & (1 << i) != 0;
          yield (
            navigation: navigation,
            fullscreen: fullscreen,
            sidebar: sidebar,
            drawerShown: bit(0),
            wide: bit(1),
            kioskLocked: bit(2),
            siteOnScreen: bit(3),
            legacyWebspace: bit(4),
            revealed: bit(5),
            narrowRail: bit(6),
            stripHidden: bit(7),
            wideRail: bit(8),
          );
        }
      }
    }
  }
}

bool _nothing(NavigationSurfaces s) =>
    !s.strip &&
    s.dock == SidebarDock.none &&
    s.float == SidebarFloat.none &&
    !s.arrowTab &&
    !s.closeTab &&
    !s.tabCountButton &&
    !s.stripButton;

/// A rule every input keeps, named by the requirement it encodes.
enum Rule {
  kioskShowsNothing('KIOSK-002: a locked kiosk shows no navigation'),
  noSiteShowsNothing('TAB-030, TAB-036: the webspaces screen docks no '
      'sidebar and no rail and shows no tab: nothing but the legacy design\'s '
      'picked webspace over it as the drawer'),
  fullscreenOneWayBack('FS-007, FS-009: full screen with a site on screen '
      'leaves exactly one way to the navigation'),
  fullscreenDocksNothing('FS-007: full screen never docks the sidebar'),
  stripOrSidebar('TAB-030: the strip never shows with a docked or floating '
      'sidebar'),
  stripOrItsButton('TAB-038: the strip\'s button never shows with the strip'),
  arrowTabNotDockedOpen('TAB-036: the arrow tab never shows beside the '
      'sidebar docked open'),
  stripNavigationNoSidebar('TAB-030: the strip navigation never docks or '
      'floats a sidebar'),
  railNeedsAPointer('TAB-033: the rail docks only where it may: a narrow '
      'window\'s where a pointer or remote drives it, a wide one\'s where a '
      'pointer can rest on it'),
  closeTabOnTheDockedSidebar('TAB-033: the close tab shows only on the edge '
      'of the sidebar docked open, where no rail docks'),
  oneTabAtATime('TAB-032, TAB-033: the arrow tab and the close tab never '
      'show together');

  const Rule(this.why);
  final String why;

  bool holds(NavigationQuery q, {required NavigationSurfaces s}) =>
      switch (this) {
        kioskShowsNothing => !q.kioskLocked || _nothing(s),
        noSiteShowsNothing => q.siteOnScreen ||
            _nothing(s) ||
            (s.float == SidebarFloat.drawer &&
                q.drawerShown &&
                q.legacyWebspace &&
                q.navigation == SiteNavigation.sidebar &&
                _nothing(_with(s, float: SidebarFloat.none))),
        fullscreenOneWayBack => !q.fullscreen ||
            q.kioskLocked ||
            !q.siteOnScreen ||
            [
                  s.strip,
                  s.stripButton,
                  s.arrowTab,
                  s.float != SidebarFloat.none,
                ].where((shown) => shown).length ==
                1,
        fullscreenDocksNothing => !q.fullscreen || s.dock == SidebarDock.none,
        stripOrSidebar => !s.strip ||
            (s.dock == SidebarDock.none && s.float == SidebarFloat.none),
        stripOrItsButton => !(s.strip && s.stripButton),
        arrowTabNotDockedOpen => !(s.arrowTab && s.dock == SidebarDock.full),
        stripNavigationNoSidebar => q.navigation != SiteNavigation.strip ||
            (s.dock == SidebarDock.none && s.float == SidebarFloat.none),
        railNeedsAPointer => s.dock != SidebarDock.rail ||
            (q.wide ? q.wideRail : q.narrowRail),
        closeTabOnTheDockedSidebar => !s.closeTab ||
            (s.dock == SidebarDock.full && q.wide && !q.wideRail),
        oneTabAtATime => !(s.arrowTab && s.closeTab),
      };
}

/// The rules [decide] breaks, each with the first input that breaks it.
Map<Rule, NavigationQuery> broken(Decide decide) {
  final found = <Rule, NavigationQuery>{};
  for (final q in everyQuery()) {
    final s = decide(q);
    for (final rule in Rule.values) {
      if (!rule.holds(q, s: s)) found.putIfAbsent(rule, () => q);
    }
  }
  return found;
}

NavigationSurfaces _with(
  NavigationSurfaces s, {
  bool? strip,
  SidebarDock? dock,
  SidebarFloat? float,
  bool? arrowTab,
  bool? closeTab,
  bool? tabCountButton,
  bool? stripButton,
}) =>
    (
      strip: strip ?? s.strip,
      dock: dock ?? s.dock,
      float: float ?? s.float,
      arrowTab: arrowTab ?? s.arrowTab,
      closeTab: closeTab ?? s.closeTab,
      tabCountButton: tabCountButton ?? s.tabCountButton,
      stripButton: stripButton ?? s.stripButton,
    );

/// A planted mistake: the decision with one fact moved, and the rule that
/// must catch it.
typedef Planted = ({String mistake, Rule caughtBy, Decide decide});

final List<Planted> planted = [
  (
    mistake: 'a locked kiosk keeps the strip',
    caughtBy: Rule.kioskShowsNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.kioskLocked && q.navigation == SiteNavigation.strip
          ? _with(s, strip: true)
          : s;
    },
  ),
  (
    mistake: 'the webspace list keeps the tab-count button',
    caughtBy: Rule.noSiteShowsNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.siteOnScreen ? s : _with(s, tabCountButton: true);
    },
  ),
  (
    mistake: 'full screen hides the strip\'s button too',
    caughtBy: Rule.fullscreenOneWayBack,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.fullscreen && q.navigation == SiteNavigation.strip
          ? _with(s, stripButton: false)
          : s;
    },
  ),
  (
    mistake: 'full screen keeps the arrow tab beside the revealed sidebar',
    caughtBy: Rule.fullscreenOneWayBack,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.fullscreen && q.navigation == SiteNavigation.sidebar
          ? _with(s, arrowTab: true)
          : s;
    },
  ),
  (
    mistake: 'full screen keeps the rail docked',
    caughtBy: Rule.fullscreenDocksNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.fullscreen && q.navigation == SiteNavigation.sidebar
          ? _with(s, dock: SidebarDock.rail)
          : s;
    },
  ),
  (
    mistake: 'the strip shows beside the docked sidebar',
    caughtBy: Rule.stripOrSidebar,
    decide: (q) {
      final s = navigationSurfaces(q);
      return s.dock == SidebarDock.full ? _with(s, strip: true) : s;
    },
  ),
  (
    mistake: 'the strip\'s button stays once the strip shows',
    caughtBy: Rule.stripOrItsButton,
    decide: (q) {
      final s = navigationSurfaces(q);
      return s.strip ? _with(s, stripButton: true) : s;
    },
  ),
  (
    mistake: 'the arrow tab shows while the sidebar is docked open',
    caughtBy: Rule.arrowTabNotDockedOpen,
    decide: (q) {
      final s = navigationSurfaces(q);
      return s.dock == SidebarDock.full ? _with(s, arrowTab: true) : s;
    },
  ),
  (
    mistake: 'the legacy design docks its picked webspace beside the '
        'webspace list on a wide window, as it did before',
    caughtBy: Rule.noSiteShowsNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return !q.siteOnScreen &&
              q.legacyWebspace &&
              q.wide &&
              q.navigation == SiteNavigation.sidebar &&
              !q.kioskLocked
          ? _with(s, dock: SidebarDock.full, float: SidebarFloat.none)
          : s;
    },
  ),
  (
    mistake: 'the webspace list docks the rail where a narrow window docks '
        'one (v0.5.2\'s add-site line on a phone)',
    caughtBy: Rule.noSiteShowsNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return !q.siteOnScreen &&
              !q.wide &&
              q.narrowRail &&
              q.navigation == SiteNavigation.sidebar &&
              !q.kioskLocked
          ? _with(s, dock: SidebarDock.rail)
          : s;
    },
  ),
  (
    mistake: 'the webspace list keeps the arrow tab under the drawer',
    caughtBy: Rule.noSiteShowsNothing,
    decide: (q) {
      final s = navigationSurfaces(q);
      return !q.siteOnScreen && s.float == SidebarFloat.drawer
          ? _with(s, arrowTab: true)
          : s;
    },
  ),
  (
    mistake: 'a touch-only iPad held sideways keeps the rail',
    caughtBy: Rule.railNeedsAPointer,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.wide &&
              !q.wideRail &&
              q.sidebar == SidebarState.collapsed &&
              q.navigation == SiteNavigation.sidebar &&
              !q.fullscreen &&
              !q.kioskLocked &&
              q.siteOnScreen
          ? _with(s, dock: SidebarDock.rail, arrowTab: false)
          : s;
    },
  ),
  (
    mistake: 'the close tab shows beside a sidebar a pointer can put away',
    caughtBy: Rule.closeTabOnTheDockedSidebar,
    decide: (q) {
      final s = navigationSurfaces(q);
      return s.dock == SidebarDock.full ? _with(s, closeTab: true) : s;
    },
  ),
  (
    mistake: 'the close tab stays once the sidebar is hidden',
    caughtBy: Rule.oneTabAtATime,
    decide: (q) {
      final s = navigationSurfaces(q);
      return s.arrowTab && q.wide && !q.wideRail
          ? _with(s, closeTab: true)
          : s;
    },
  ),
  (
    mistake: 'the strip navigation opens the phone\'s drawer',
    caughtBy: Rule.stripNavigationNoSidebar,
    decide: (q) {
      final s = navigationSurfaces(q);
      return q.navigation == SiteNavigation.strip && q.drawerShown
          ? _with(s, float: SidebarFloat.drawer)
          : s;
    },
  ),
];

void main() {
  test('every input is enumerated once', () {
    final all = everyQuery().toList();
    expect(all.length,
        SiteNavigation.values.length * SidebarState.values.length * 2 * 512);
    expect(all.toSet().length, all.length);
  });

  for (final rule in Rule.values) {
    test('${rule.why}, for every input', () {
      final q = broken(navigationSurfaces)[rule];
      expect(q, isNull, reason: 'broken at $q');
    });
  }

  for (final p in planted) {
    test('${p.caughtBy.why}: caught when ${p.mistake} (planted)', () {
      expect(broken(p.decide), contains(p.caughtBy));
    });
  }

  test('every rule is caught by a planted mistake', () {
    expect({for (final p in planted) p.caughtBy}, Rule.values.toSet());
  });
}

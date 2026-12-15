// Site navigation: the strip or the sidebar, set where its control rests,
// and the one-time read of an earlier build's choice into it, so no layout
// shows more of the page than it did on upgrade.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/site_navigation.dart';

void main() {
  setUp(() async {
    isDemoMode = false;
    SharedPreferences.setMockInitialValues({});
    AppPref.loadAll(await SharedPreferences.getInstance());
  });

  group('siteNavigationFrom', () {
    test('a strip, pinned or behind its button, maps to the strip', () {
      for (final (showTabStrip, tabBarButton) in [
        (false, true),
        (true, false),
        (true, true),
      ]) {
        expect(
          siteNavigationFrom(
              showTabStrip: showTabStrip, tabBarButton: tabBarButton),
          (navigation: SiteNavigation.strip, sidebarHidden: false),
        );
      }
    });

    test('TAB-030 no strip maps to the sidebar hidden behind its arrow tab',
        () {
      expect(
        siteNavigationFrom(showTabStrip: false, tabBarButton: false),
        (navigation: SiteNavigation.sidebar, sidebarHidden: true),
      );
    });
  });

  group('loadSiteNavigation', () {
    Future<SharedPreferences> launch(Map<String, Object> stored) async {
      SharedPreferences.setMockInitialValues(stored);
      final prefs = await SharedPreferences.getInstance();
      AppPref.loadAll(prefs);
      await loadSiteNavigation(prefs);
      return prefs;
    }

    test('reads the strip prefs once into the new choice (TAB-030)', () async {
      final prefs = await launch({'tabBarButton': true});
      expect(currentSiteNavigation, SiteNavigation.strip);
      expect(prefs.get(AppPref.siteNavigation.key), 'strip');
    });

    test('reads the strip button under its name before v0.2.7', () async {
      await launch({'tabBarButtonInFullscreen': true});
      expect(currentSiteNavigation, SiteNavigation.strip);
    });

    test('leaves a choice already made', () async {
      await launch({'siteNavigation': 'sidebar', 'tabBarButton': true});
      expect(currentSiteNavigation, SiteNavigation.sidebar);
    });

    test('TAB-030 a new install starts with the sidebar hidden', () async {
      final prefs = await launch({});
      expect(currentSiteNavigation, SiteNavigation.sidebar);
      expect(currentSidebarState, SidebarState.hidden);
      expect(prefs.get(AppPref.siteNavigation.key), 'sidebar');
    });

    test('TAB-030 the tab button an earlier build saved becomes the sidebar '
        'hidden behind its arrow tab', () async {
      final prefs = await launch(
          {'siteNavigation': 'tabButton', 'sidebarState': 'open'});
      expect(currentSiteNavigation, SiteNavigation.sidebar);
      expect(currentSidebarState, SidebarState.hidden);
      expect(prefs.get(AppPref.siteNavigation.key), 'sidebar');
    });
  });

  test('an old backup imports its strip choice (TAB-030)', () {
    final prefs = resolveExportedAppPrefs(
        {'showTabStrip': true, 'tabStripInFullscreen': true});
    expect(prefs[AppPref.siteNavigation.key], 'strip');
  });

  test('TAB-030 a backup that names the tab button imports the sidebar hidden',
      () {
    final prefs = resolveExportedAppPrefs(
        {'siteNavigation': 'tabButton', 'sidebarState': 'open'});
    expect(prefs[AppPref.siteNavigation.key], 'sidebar');
    expect(prefs[AppPref.sidebarState.key], 'hidden');
  });

  test('a backup that names the choice keeps it over the old keys', () {
    final prefs = resolveExportedAppPrefs(
        {'siteNavigation': 'sidebar', 'tabBarButton': true});
    expect(prefs[AppPref.siteNavigation.key], 'sidebar');
  });

  test('the sidebar shows squares by default and starts hidden (TAB-030)', () {
    expect(currentSidebarStyle, SidebarStyle.squares);
    expect(currentSidebarState, SidebarState.hidden);
  });

  test('a stored value no build wrote reads as the default', () async {
    SharedPreferences.setMockInitialValues(
        {'siteNavigation': 'carousel', 'sidebarState': 'folded'});
    AppPref.loadAll(await SharedPreferences.getInstance());
    expect(currentSiteNavigation, SiteNavigation.sidebar);
    expect(currentSidebarState, SidebarState.hidden);
  });

  test('TAB-038 switching to the strip or the sidebar sets where it rests',
      () async {
    await useSiteNavigation(SiteNavigation.strip, hidden: true);
    expect(currentSiteNavigation, SiteNavigation.strip);
    expect(AppPref.siteStripHidden.value, isTrue);

    await useSiteNavigation(SiteNavigation.sidebar, hidden: true);
    expect(currentSiteNavigation, SiteNavigation.sidebar);
    expect(currentSidebarState, SidebarState.hidden);

    await useSiteNavigation(SiteNavigation.strip, hidden: false);
    expect(AppPref.siteStripHidden.value, isFalse);
    await useSiteNavigation(SiteNavigation.sidebar, hidden: false);
    expect(currentSidebarState, SidebarState.open);
  });
}

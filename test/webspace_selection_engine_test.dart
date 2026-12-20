import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/webspace_selection_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/webspace_model.dart';

void main() {
  group('WebspaceSelectionEngine.setSiteMembership', () {
    final a = SiteId('a'), b = SiteId('b'), c = SiteId('c');
    List<Webspace> spaces() => [
          Webspace.all(),
          Webspace(id: WebspaceId('work'), name: 'Work', siteIds: [a, b]),
          Webspace(id: WebspaceId('home'), name: 'Home', siteIds: [b]),
          Webspace(id: WebspaceId('read'), name: 'Read', siteIds: [c]),
        ];

    test(
        'a site joins at the end, leaves without moving the others, '
        'and All is left alone (EDIT-011)', () {
      final webspaces = spaces();
      final changed = WebspaceSelectionEngine.setSiteMembership(webspaces,
          site: b,
          spaces: {WebspaceId('work'), WebspaceId('read'), WebspaceId.all});
      expect(changed, isTrue);
      expect([for (final ws in webspaces) ws.siteIds], [
        isEmpty,
        [a, b],
        isEmpty,
        [c, b],
      ]);
    });

    test('the membership it already has changes nothing', () {
      final webspaces = spaces();
      final changed = WebspaceSelectionEngine.setSiteMembership(webspaces,
          site: b, spaces: {WebspaceId('work'), WebspaceId('home')});
      expect(changed, isFalse);
      expect([for (final ws in webspaces) ws.siteIds],
          [isEmpty, [a, b], [b], [c]]);
    });
  });

  group('WebspaceSelectionEngine.filteredSiteIndices', () {
    test('returns empty when no webspace is selected', () {
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: null,
        webspaces: [Webspace(id: WebspaceId('w1'), name: 'A', siteIndices: [0, 1])],
        siteCount: 2,
      );
      expect(result, isEmpty);
    });

    test('returns every index for the All webspace (WEBSPACE-009)', () {
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: WebspaceId.all,
        webspaces: const [],
        siteCount: 3,
      );
      expect(result, [0, 1, 2]);
    });

    test('returns empty for All webspace when no sites', () {
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: WebspaceId.all,
        webspaces: const [],
        siteCount: 0,
      );
      expect(result, isEmpty);
    });

    test('returns the webspace siteIndices when selected (WEBSPACE-004)', () {
      final ws = Webspace(id: WebspaceId('w1'), name: 'A', siteIndices: [2, 0, 1]);
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: WebspaceId('w1'),
        webspaces: [ws],
        siteCount: 3,
      );
      expect(result, [2, 0, 1]);
    });

    test('filters out-of-bounds entries without reordering', () {
      final ws = Webspace(id: WebspaceId('w1'), name: 'A', siteIndices: [2, 99, 0, -1, 1]);
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: WebspaceId('w1'),
        webspaces: [ws],
        siteCount: 3,
      );
      expect(result, [2, 0, 1]);
    });

    test('returns empty list for unknown webspace id', () {
      final result = WebspaceSelectionEngine.filteredSiteIndices(
        selectedWebspaceId: WebspaceId('does-not-exist'),
        webspaces: [Webspace(id: WebspaceId('w1'), name: 'A', siteIndices: [0])],
        siteCount: 1,
      );
      expect(result, isEmpty);
    });
  });

  group('WebspaceSelectionEngine.indicesToResetOnShortcutLaunch', () {
    // HS-007
    test('resets flagged siblings sharing a named webspace with the launched site (AOH-004)', () {
      // Banking webspace: A (launched) and B (flagged); Mail: C (flagged
      // but unrelated). Tap on A's shortcut should reset B, not C.
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace(id: WebspaceId('banking'), name: 'Banking', siteIndices: [0, 1]),
          Webspace(id: WebspaceId('mail'), name: 'Mail', siteIndices: [2]),
        ],
        flag: (i) => i == 1 || i == 2,
      );
      expect(result, {1});
    });

    test('includes the launched site when it satisfies the flag', () {
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace(id: WebspaceId('banking'), name: 'Banking', siteIndices: [0]),
        ],
        flag: (i) => true,
      );
      expect(result, {0});
    });

    test('excludes the launched site when its flag is false but resets siblings', () {
      // The launched site itself is unflagged (e.g. user opened a shortcut
      // for a non-banking site that happens to share a webspace with a
      // flagged one). Sibling propagation still runs.
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace(id: WebspaceId('mixed'), name: 'Mixed', siteIndices: [0, 1]),
        ],
        flag: (i) => i == 1,
      );
      expect(result, {1});
    });

    test('skips the synthetic All webspace when computing siblings', () {
      // The launched site lives in "All" and a named webspace; only the
      // named webspace anchors the propagation. Without this, every site
      // in the app would reset on any shortcut tap.
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace.all()..siteIndices = [0, 1, 2, 3],
          Webspace(id: WebspaceId('banking'), name: 'Banking', siteIndices: [0, 2]),
        ],
        flag: (i) => true,
      );
      expect(result, {0, 2});
    });

    test('returns empty when launchedIndex is negative', () {
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: -1,
        webspaces: [Webspace(id: WebspaceId('w'), name: 'W', siteIndices: [0])],
        flag: (i) => true,
      );
      expect(result, isEmpty);
    });

    test('only the launched site resets when it lives only in the All webspace', () {
      // No named webspace contains the launched site, so siblings cannot
      // be inferred. The launched site itself is still anchored — if its
      // flag is true, it resets via its own toJson trip plus this set.
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace(id: WebspaceId('other'), name: 'Other', siteIndices: [1, 2]),
        ],
        flag: (i) => true,
      );
      expect(result, {0});
    });

    test('site in multiple named webspaces resets union of flagged members', () {
      final result = WebspaceSelectionEngine.indicesToResetOnShortcutLaunch(
        launchedIndex: 0,
        webspaces: [
          Webspace(id: WebspaceId('banking'), name: 'Banking', siteIndices: [0, 1]),
          Webspace(id: WebspaceId('work'), name: 'Work', siteIndices: [0, 2, 3]),
          Webspace(id: WebspaceId('misc'), name: 'Misc', siteIndices: [4]),
        ],
        flag: (i) => i == 1 || i == 3 || i == 4,
      );
      // Misc is unrelated to A, so 4 stays.
      expect(result, {1, 3});
    });
  });


  group('WebspaceSelectionEngine.followSite (WEBSPACE-021)', () {
    final mail = SiteId('mail'), docs = SiteId('docs'), forum = SiteId('forum');
    final work = WebspaceId('work'),
        travel = WebspaceId('travel'),
        home = WebspaceId('home');
    final webspaces = [
      Webspace.all(),
      Webspace(id: home, name: 'Personal', siteIds: [docs]),
      Webspace(id: work, name: 'Work', siteIds: [mail, docs]),
      Webspace(id: travel, name: 'Travel', siteIds: [mail]),
    ];
    WebspaceId? follow(SiteId site,
            {required WebspaceId? selected, WebspaceId? openedFrom}) =>
        WebspaceSelectionEngine.followSite(
          site: site,
          selected: selected,
          openedFrom: openedFrom,
          webspaces: webspaces,
        );

    test('a named webspace that holds the site stays', () {
      expect(follow(mail, selected: work, openedFrom: travel), isNull);
    });

    test('elsewhere the site goes where it was last opened from', () {
      expect(follow(mail, selected: home, openedFrom: travel), travel);
      expect(follow(mail, selected: WebspaceId.all, openedFrom: travel),
          travel);
      expect(follow(mail, selected: null, openedFrom: travel), travel);
    });

    test('a site last opened from All goes to All, and All stays', () {
      expect(follow(mail, selected: home, openedFrom: WebspaceId.all),
          WebspaceId.all);
      expect(follow(mail, selected: WebspaceId.all, openedFrom: WebspaceId.all),
          isNull);
    });

    test('with nothing remembered All stays, and a webspace that leaves '
        'the site out gives way to the first that holds it', () {
      expect(follow(mail, selected: WebspaceId.all), isNull);
      expect(follow(mail, selected: home), work);
    });

    test('a remembered webspace that no longer holds the site, or is gone, '
        'is passed over', () {
      expect(follow(mail, selected: home, openedFrom: home), work);
      expect(follow(mail, selected: home, openedFrom: WebspaceId('gone')),
          work);
    });

    test('a webspace holds its own sites, and All holds every one', () {
      bool holds(WebspaceId? id) => WebspaceSelectionEngine.holdsSite(
          site: mail, webspace: id, webspaces: webspaces);
      expect([holds(work), holds(home), holds(WebspaceId.all), holds(null)],
          [true, false, true, false]);
    });

    test('a site no named webspace holds goes to All', () {
      expect(follow(forum, selected: home), WebspaceId.all);
      expect(follow(forum, selected: WebspaceId.all), isNull);
    });

    WebspaceId? back(SiteId site,
            {required WebspaceId? selected,
            required List<WebspaceId?> recent}) =>
        WebspaceSelectionEngine.backToSite(
          site: site,
          selected: selected,
          recent: recent,
          webspaces: webspaces,
        );

    test('the sidebar folding goes back to the latest webspace it showed '
        'that holds the site on screen (WEBSPACE-021)', () {
      expect(back(mail, selected: home, recent: [work, travel]), work);
      expect(back(mail, selected: home, recent: [WebspaceId.all, travel]),
          WebspaceId.all);
      expect(back(mail, selected: home, recent: [home, travel]), travel);
    });

    test('a folding sidebar that lists a webspace holding the site stays, '
        'All among them', () {
      expect(back(mail, selected: travel, recent: [work]), isNull);
      expect(back(mail, selected: WebspaceId.all, recent: [work]), isNull);
    });

    test('with no remembered webspace holding it, the fold follows the '
        'site as a link would', () {
      expect(back(mail, selected: home, recent: [null, WebspaceId('gone')]),
          work);
      expect(back(forum, selected: home, recent: const []), WebspaceId.all);
    });
  });
}

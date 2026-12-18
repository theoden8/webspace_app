import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/settings/app_design.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/library_layout.dart';

/// WEBSPACE-019: the first launch that knows Legacy design decides it once
/// from what the device holds, and leaving it starts the library at its own
/// layouts.
void main() {
  tearDown(() {
    isDemoMode = false;
    for (final pref in [
      AppPref.libraryWebspaceLayout,
      AppPref.libraryLayout,
    ]) {
      pref.debugValue = pref.fallback;
    }
    AppPref.legacyDesign.debugValue = AppPref.legacyDesign.fallback;
    AppPref.libraryHomeSites.debugValue = AppPref.libraryHomeSites.fallback;
  });

  /// The design a launch settles on for a device that holds [stored], and
  /// what it leaves stored.
  Future<(bool, Object?)> launch(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues(stored);
    final prefs = await SharedPreferences.getInstance();
    AppPref.loadAll(prefs);
    await loadDesignChoices(prefs);
    return (AppPref.legacyDesign.value, prefs.get(AppPref.legacyDesign.key));
  }

  /// Whether a launch on a device that holds [stored] lists every site on
  /// the library's home, and what it leaves stored.
  Future<(bool, Object?)> homeSites(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues(stored);
    final prefs = await SharedPreferences.getInstance();
    AppPref.loadAll(prefs);
    await loadDesignChoices(prefs);
    return (
      AppPref.libraryHomeSites.value,
      prefs.get(AppPref.libraryHomeSites.key),
    );
  }

  test('WEBSPACE-022 a new install lists every site on the home and keeps '
      'it once it saves sites', () async {
    expect(await homeSites({}), (true, true));
    final prefs = await SharedPreferences.getInstance();
    expect(await homeSites({
      ...{for (final k in prefs.getKeys()) k: prefs.get(k)!},
      'webViewModels': ['{}'],
    }), (true, true));
  });

  for (final key in ['webViewModels', 'webspaces']) {
    test('WEBSPACE-022 a device an earlier build saved $key on keeps a home '
        'of webspaces', () async {
      expect(await homeSites({key: ['{}']}), (false, false));
    });
  }

  test('WEBSPACE-022 a stored choice is never decided again', () async {
    expect(await homeSites({AppPref.libraryHomeSites.key: false}),
        (false, false));
    expect(
        await homeSites({
          'webViewModels': ['{}'],
          AppPref.libraryHomeSites.key: true,
        }),
        (true, true));
  });

  test('WEBSPACE-022 demo mode decides without writing', () async {
    isDemoMode = true;
    expect(await homeSites({}), (true, null));
  });

  test('WEBSPACE-019 a new install starts in the library and keeps it once '
      'it saves sites', () async {
    expect(await launch({}), (false, false));
    final prefs = await SharedPreferences.getInstance();
    expect(await launch({
      ...{for (final k in prefs.getKeys()) k: prefs.get(k)!},
      'webViewModels': ['{}'],
      'webspaces': ['{}'],
    }), (false, false));
  });

  for (final key in ['webViewModels', 'webspaces']) {
    test('WEBSPACE-019 a device an earlier build saved $key on keeps the '
        'legacy design', () async {
      expect(await launch({key: ['{}']}), (true, true));
    });
  }

  test('WEBSPACE-019 a device that ran Alternative design keeps the library',
      () async {
    final ran = {
      'webViewModels': ['{}'],
      AppPref.developerMode.key: true,
      'experimentalFolderLibrary': true,
    };
    expect(await launch(ran), (false, false));
    expect(await launch({...ran, AppPref.developerMode.key: false}),
        (true, true),
        reason: 'the switch counted only with developer mode on');
    expect(await launch({...ran, 'experimentalFolderLibrary': 'yes'}),
        (true, true),
        reason: 'a wrong-typed switch reads as off');
  });

  test('WEBSPACE-019 a stored choice is never decided again', () async {
    expect(
        await launch({'webViewModels': ['{}'], AppPref.legacyDesign.key: false}),
        (false, false));
    expect(await launch({AppPref.legacyDesign.key: true}), (true, true));
  });

  test('WEBSPACE-019 demo mode decides without writing', () async {
    isDemoMode = true;
    expect(await launch({'webViewModels': ['{}']}), (true, null));
  });

  test('WEBSPACE-019 leaving Legacy design starts the library at a list of '
      'webspaces and Automatic folders; entering it leaves them', () async {
    SharedPreferences.setMockInitialValues({});
    AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.grid.name;
    AppPref.libraryLayout.debugValue = LibraryLayout.list.name;
    await chooseLegacyDesign(on: true);
    expect(AppPref.legacyDesign.value, isTrue);
    expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.grid.name);
    expect(AppPref.libraryLayout.value, LibraryLayout.list.name);

    await chooseLegacyDesign(on: false);
    expect(AppPref.legacyDesign.value, isFalse);
    expect(LibraryLayout.of(AppPref.libraryWebspaceLayout.value),
        LibraryLayout.list);
    expect(LibraryLayout.of(AppPref.libraryLayout.value), LibraryLayout.auto);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(AppPref.legacyDesign.key), isFalse);
    expect(prefs.getString(AppPref.libraryWebspaceLayout.key), 'list');
    expect(prefs.getString(AppPref.libraryLayout.key), 'auto');
  });

  test('WEBSPACE-019 a new install shows its webspaces as a list and its '
      'folders Automatic', () {
    expect(AppPref.legacyDesign.fallback, isFalse);
    expect(LibraryLayout.of(AppPref.libraryWebspaceLayout.fallback),
        LibraryLayout.list);
    expect(LibraryLayout.of(AppPref.libraryLayout.fallback),
        LibraryLayout.auto);
  });
}

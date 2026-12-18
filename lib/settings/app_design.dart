import 'package:shared_preferences/shared_preferences.dart';

import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/pref_read.dart';

/// What a build before [AppPref.legacyDesign] saved: the sites
/// (`SiteListStore`), the webspaces (`ShellStore`), and the Alternative
/// design experiment's switch, which developer mode gated.
const String _sitesKey = 'webViewModels';
const String _webspacesKey = 'webspaces';
const String _alternativeDesignKey = 'experimentalFolderLibrary';

/// Loads the choices that a device an earlier build ran on keeps as that
/// build showed them, deciding each once, on the first launch that knows it:
/// [AppPref.legacyDesign] (WEBSPACE-019), the legacy design unless developer
/// mode and Alternative design were both on, else the library; and
/// [AppPref.libraryHomeSites] (WEBSPACE-022), off there, so its home keeps
/// listing webspaces alone. A device that saved no site and no webspace
/// starts in the library with every site on its home.
Future<void> loadDesignChoices(SharedPreferences prefs) async {
  final ranBefore =
      prefs.containsKey(_sitesKey) || prefs.containsKey(_webspacesKey);
  if (prefs.containsKey(AppPref.legacyDesign.key)) {
    AppPref.legacyDesign.load(prefs);
  } else {
    final ranLibrary = AppPref.developerMode.stored(prefs) &&
        readPrefAs<bool>(prefs, key: _alternativeDesignKey) == true;
    await AppPref.legacyDesign.set(ranBefore && !ranLibrary);
  }
  if (prefs.containsKey(AppPref.libraryHomeSites.key)) {
    AppPref.libraryHomeSites.load(prefs);
  } else {
    await AppPref.libraryHomeSites.set(!ranBefore);
  }
}

/// The two home screens, as Appearance names them: Folders, where each
/// webspace opens as a folder of site icons, and Drawer, the list and side
/// menu of earlier versions, which [AppPref.legacyDesign] saves.
enum AppDesign {
  folders,
  drawer;

  static AppDesign get current =>
      AppPref.legacyDesign.value ? AppDesign.drawer : AppDesign.folders;

  Future<void> choose() => chooseLegacyDesign(on: this == AppDesign.drawer);
}

/// Sets [AppPref.legacyDesign]. Leaving the legacy design starts the library
/// at its own layouts, the webspaces a list and each webspace's sites
/// Automatic, whatever they were left at (WEBSPACE-019).
Future<void> chooseLegacyDesign({required bool on}) async {
  if (!on) {
    for (final layout in [
      AppPref.libraryWebspaceLayout,
      AppPref.libraryLayout,
    ]) {
      await layout.set(layout.fallback);
    }
  }
  await AppPref.legacyDesign.set(on);
}

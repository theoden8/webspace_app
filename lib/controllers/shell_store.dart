import 'package:webspace/settings/site_ids.dart';
import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/services/archive_membership_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/pref_read.dart';
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';

/// What the page saves beside its sites: the theme, the global user scripts,
/// the webspaces, and which webspace and site were on screen.
class ShellStore {
  ShellStore(this._sites);

  final SiteRuntime _sites;

  /// Told after each save, for what reads the saved values outside the app
  /// (the home screen widgets).
  void Function()? onSaved;

  AppThemeSettings _theme = const AppThemeSettings();

  /// The app's theme; every site's webview follows it unless the site sets
  /// its own, so setting it sets [WebViewModel.appTheme] too.
  AppThemeSettings get theme => _theme;
  set theme(AppThemeSettings value) {
    _theme = value;
    WebViewModel.appTheme = value.themeMode.webViewTheme;
  }
  List<UserScriptConfig> globalUserScripts = [];

  /// Reads the theme, carrying over the two formats before it; with none
  /// saved, the default, which the sites follow too.
  void loadTheme(SharedPreferences prefs) {
    var read = const AppThemeSettings();
    final savedThemeSettings = readPrefAs<int>(prefs, key: 'themeSettings');
    if (savedThemeSettings != null) {
      read = AppThemeSettings.fromStorageIndex(savedThemeSettings);
    } else {
      // Try to migrate from old appTheme format
      final savedAppTheme = readPrefAs<int>(prefs, key: 'appTheme');
      if (savedAppTheme != null &&
          0 <= savedAppTheme &&
          savedAppTheme < AppTheme.values.length) {
        read = AppTheme.values[savedAppTheme].settings;
      } else {
        // Migrate from old themeMode if exists
        final oldThemeMode = readPrefAs<int>(prefs, key: 'themeMode');
        if (oldThemeMode != null) {
          // Map old ThemeMode to new settings (assuming green was the old color)
          switch (oldThemeMode) {
            case 0: // ThemeMode.system
              read = AppThemeSettings(themeMode: ThemeMode.system, accentColor: AccentColor.green);
              break;
            case 1: // ThemeMode.light
              read = AppThemeSettings(themeMode: ThemeMode.light, accentColor: AccentColor.green);
              break;
            case 2: // ThemeMode.dark
              read = AppThemeSettings(themeMode: ThemeMode.dark, accentColor: AccentColor.green);
              break;
            default:
              read = const AppThemeSettings();
          }
        }
      }
    }
    theme = read;
  }

  Future<void> saveCurrentIndex() async {
    if (isDemoMode) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('currentIndex', _sites.current == null ? 10000 : _sites.current!);
  }

  Future<void> saveTheme() async {
    if (isDemoMode) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('themeSettings', theme.toStorageIndex());
    onSaved?.call();
  }

  Future<void> saveGlobalUserScripts() async {
    if (isDemoMode) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final json = globalUserScripts.map((s) => jsonEncode(s.toJson())).toList();
    await prefs.setStringList('globalUserScripts', json);
  }

  Future<void> loadGlobalUserScripts() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final json = prefs.getStringList('globalUserScripts');
    if (json == null) return;
    final loaded = <UserScriptConfig>[];
    for (var i = 0; i < json.length; i++) {
      try {
        final decoded = jsonDecode(json[i]);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('a script is not a JSON object');
        }
        loaded.add(UserScriptConfig.fromJson(decoded));
      } on FormatException catch (e) {
        LogTag.boot.warning(
            'Skipped malformed global user script at index $i: $e');
      }
    }
    globalUserScripts = loaded;
  }

  /// Migrate pre-opt-in data: older builds ran every enabled global script
  /// on every site. After switching to per-site opt-in, sites that haven't
  /// declared [WebViewModel.enabledGlobalScriptIds] would silently lose
  /// their global scripts. On the first launch that checks, each site with
  /// an empty opt-in set is opted into every global defined then, and the
  /// marker is set whether or not there was anything to fill: a script added
  /// later is the opt-in model's, and the sites left out of it are the
  /// user's choice (US-001d). True when a site was filled and needs saving.
  Future<bool> migrateGlobalScriptOptIn() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('globalUserScriptsOptInMigrated') == true) return false;
    final allIds = {for (final s in globalUserScripts) s.id};
    var filled = false;
    for (final model in _sites.models) {
      if (allIds.isNotEmpty && model.enabledGlobalScriptIds.isEmpty) {
        model.enabledGlobalScriptIds = {...allIds};
        filled = true;
      }
    }
    await prefs.setBool('globalUserScriptsOptInMigrated', true);
    return filled;
  }

  Set<SiteId> get archivedSiteIds => {
        for (final m in _sites.models)
          if (m.isArchiveTier) m.siteId,
      };

  Future<void> saveWebspaces() async {
    if (isDemoMode) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    // Archive-tier collections and archived siteIds live in `_sites.webspaces`
    // for rendering while open but must not enter app-tier persistence
    // (the archive's own encrypted state carries them).
    List<String> webspacesJson = ArchiveMembershipEngine.persistable(
      _sites.webspaces,
      archivedSiteIds: archivedSiteIds,
    ).map((webspace) => jsonEncode(webspace.toJson())).toList();
    await prefs.setStringList('webspaces', webspacesJson);
    onSaved?.call();
  }

  Future<void> saveSelectedWebspaceId() async {
    if (isDemoMode) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    if (_sites.selectedWebspaceId != null) {
      await prefs.setString('selectedWebspaceId', _sites.selectedWebspaceId!);
    } else {
      await prefs.remove('selectedWebspaceId');
    }
    onSaved?.call();
  }

  /// Reads the webspaces into the runtime, "All" first.
  Future<void> loadWebspaces() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    List<String>? webspacesJson = prefs.getStringList('webspaces');

    if (webspacesJson != null) {
      final loadedWebspaces = <Webspace>[];
      for (var i = 0; i < webspacesJson.length; i++) {
        try {
          final decoded = jsonDecode(webspacesJson[i]);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('a webspace is not a JSON object');
          }
          loadedWebspaces.add(Webspace.fromJson(decoded));
        } on FormatException catch (e) {
          LogTag.boot.warning('Skipped malformed webspace at index $i: $e');
        }
      }

      _sites.webspaces.addAll(loadedWebspaces);
    }

    _ensureAllWebspaceExists();

    _sites.selectedWebspaceId =
        WebspaceId.parse(prefs.getString('selectedWebspaceId'));

    if (_sites.selectedWebspaceId == null) {
      _sites.selectedWebspaceId = WebspaceId.all;
    }
  }

  void _ensureAllWebspaceExists() {
    final hasAll = _sites.webspaces.any((ws) => ws.id == WebspaceId.all);

    if (!hasAll) {
      _sites.webspaces.insert(0, Webspace.all());
    } else {
      // Ensure "All" is at the beginning
      final allIndex = _sites.webspaces.indexWhere((ws) => ws.id == WebspaceId.all);
      if (allIndex > 0) {
        final allWebspace = _sites.webspaces.removeAt(allIndex);
        _sites.webspaces.insert(0, allWebspace);
      }
    }
  }
}

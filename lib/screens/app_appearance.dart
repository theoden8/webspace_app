import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/settings/app_design.dart';
import 'package:webspace/settings/app_locale.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/setting_labels.dart';
import 'package:webspace/settings/site_navigation.dart';
import 'package:webspace/settings/site_strip_edge.dart';
import 'package:webspace/widgets/setting_tile.dart';
import 'package:webspace/widgets/settings_rows.dart';
import 'package:webspace/widgets/icon_choice_chips.dart';
import 'package:webspace/widgets/icon_segments.dart';
import 'package:webspace/widgets/theme_icon.dart';

/// How the app itself looks: UI language, theme mode and accent colour, the
/// library or the legacy design, and in the library how large its icons
/// are.
extension on AppDesign {
  IconData get icon => switch (this) {
    AppDesign.folders => Icons.folder_outlined,
    AppDesign.drawer => Icons.view_list_outlined,
  };
}

extension on SiteStripEdge {
  ButtonSegment<SiteStripEdge> segment(AppLocalizations loc) => ButtonSegment(
        value: this,
        icon: Icon(switch (this) {
          SiteStripEdge.top => Icons.vertical_align_top,
          SiteStripEdge.bottom => Icons.vertical_align_bottom,
        }),
        tooltip: switch (this) {
          SiteStripEdge.top => loc.appSettingsSiteStripPositionTop,
          SiteStripEdge.bottom => loc.appSettingsSiteStripPositionBottom,
        },
      );
}

class AppAppearanceScreen extends StatefulWidget {
  const AppAppearanceScreen({
    super.key,
    required this.settings,
    required this.onSettingsChanged,
  });

  final AppThemeSettings settings;
  final ValueChanged<AppThemeSettings> onSettingsChanged;

  @override
  State<AppAppearanceScreen> createState() => _AppAppearanceScreenState();
}

class _AppAppearanceScreenState extends State<AppAppearanceScreen>
    with SettingsOpenGuard, RebuildOnAppPref {
  late AppThemeSettings _settings = widget.settings;

  void _updateSettings(AppThemeSettings newSettings) {
    setState(() => _settings = newSettings);
    widget.onSettingsChanged(newSettings);
  }

  /// A language override's name; the empty tag follows the system.
  Localized _languageName(AppLocalizations loc, {required String tag}) =>
      tag.isEmpty
          ? loc.appSettingsLanguageSystem
          : Localized.verbatim(languageLabelForTag(tag));

  Future<void> _pickAppLanguage() async {
    final loc = AppLocalizations.of(context);
    final tags = AppLocalizations.supportedLocales
        .map(tagForLocale)
        .toSet()
        .toList()
      ..sort((a, b) => languageLabelForTag(a)
          .toLowerCase()
          .compareTo(languageLabelForTag(b).toLowerCase()));
    final current = AppPref.appLocaleOverride.value;
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.appSettingsLanguageTitle),
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final tag in ['', ...tags])
                RadioListTile<String>(
                  value: tag,
                  groupValue: current,
                  title: Text(_languageName(loc, tag: tag)),
                  onChanged: (v) => Navigator.pop(ctx, v ?? ''),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected != null) await AppPref.appLocaleOverride.set(selected);
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(loc.appSettingsAppearance)),
      body: ListView(
        children: [
          SettingTile(
            leading: const Icon(Icons.language),
            title: loc.appSettingsLanguageTitle,
            hint: null,
            subtitle: _languageName(loc, tag: AppPref.appLocaleOverride.value),
            control: Opens(() => guardedOpen(_pickAppLanguage)),
          ),
          SettingsSection(loc.appSettingsTheme),
          IconChoiceChips<ThemeMode>(
            values: const [ThemeMode.light, ThemeMode.dark, ThemeMode.system],
            face: (mode) => (
              icon: mode.webViewTheme.icon,
              label: mode.webViewTheme.label(loc),
            ),
            value: _settings.themeMode,
            onChanged: (mode) =>
                _updateSettings(_settings.copyWith(themeMode: mode)),
          ),
          SettingsSection(loc.appSettingsAccentColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                for (final color in AccentColor.values)
                  _buildAccentColorSwatch(color),
              ],
            ),
          ),
          SettingsSection(loc.appSettingsDesign, hint: loc.appSettingsDesignHint),
          IconChoiceChips<AppDesign>(
            values: AppDesign.values,
            face: (design) => (icon: design.icon, label: design.label(loc)),
            value: AppDesign.current,
            onChanged: (design) => unawaited(design.choose()),
          ),
          const SizedBox(height: 8),
          if (!AppPref.legacyDesign.value)
            PrefSlider(
              AppPref.libraryIconSize,
              title: loc.appSettingsLibraryIconSize,
              hint: loc.appSettingsLibraryIconSizeHint,
              min: LibraryStyle.iconSizeMin,
              max: LibraryStyle.iconSizeMax,
              step: LibraryStyle.iconSizeStep,
              label: (size) => '$size%',
            ),
          // TAB-038: the sidebar and the strip are not a choice here; where
          // their control rests says which is in use.
          SettingsSection(loc.appSettingsGroupNavigation),
          SettingTile(
            title: loc.appSettingsFullscreenButton,
            hint: loc.appSettingsFullscreenButtonHint,
            control: Toggle(
              value: currentFullscreenNavigation == FullscreenNavigation.button,
              onChanged: (on) => unawaited(AppPref.fullscreenNavigation.set(
                  (on ? FullscreenNavigation.button : FullscreenNavigation.hidden)
                      .name)),
            ),
          ),
          if (railHoverOffered(
            desktop: hostIsDesktop,
            pointer: RendererBinding.instance.mouseTracker.mouseIsConnected,
          )) ...[
            SettingsSection(SiteNavigation.sidebar.label(loc)),
            SettingTile(
              title: loc.appSettingsSidebarExpandOnHover,
              hint: loc.appSettingsSidebarExpandOnHoverHint,
              control: const PrefToggle(AppPref.sidebarExpandOnHover),
            ),
          ],
          SettingsSection(SiteNavigation.strip.label(loc)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(children: [
              Expanded(child: Text(loc.appSettingsSiteStripPosition)),
              IconSegments<SiteStripEdge>(
                segments: [
                  for (final e in SiteStripEdge.values) e.segment(loc)
                ],
                selected: SiteStripEdge.current,
                onChanged: (edge) => AppPref.tabStripEdge.set(edge.name),
              ),
            ]),
          ),
          PrefSlider(
            AppPref.tabMaxWidth,
            title: loc.appSettingsTabMaxWidth,
            hint: loc.appSettingsTabMaxWidthHint,
            min: 80,
            max: 320,
            step: 10,
            label: (width) => '$width px',
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildAccentColorSwatch(AccentColor color) {
    final isSelected = _settings.accentColor == color;
    final displayColor = color.color;
    final label = color.name[0].toUpperCase() + color.name.substring(1);

    return GestureDetector(
      onTap: () => _updateSettings(_settings.copyWith(accentColor: color)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: displayColor,
              shape: BoxShape.circle,
              border: Border.all(
                color: isSelected ? Colors.white : Colors.transparent,
                width: 3,
              ),
              boxShadow: isSelected
                  ? [
                      BoxShadow(
                        color: displayColor.withOpacity(0.6),
                        blurRadius: 8,
                        spreadRadius: 2,
                      ),
                    ]
                  : null,
            ),
            child: isSelected
                ? const Icon(
                    Icons.check,
                    color: Colors.white,
                    size: 24,
                  )
                : null,
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}

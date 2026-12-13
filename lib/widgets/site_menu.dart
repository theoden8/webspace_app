import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/keyboard_shortcuts.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_native.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/bar_opener.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/shortcut_label.dart';

/// What a site's overflow menu offers, in menu order.
enum SiteMenuAction {
  newTab,
  backToWebspaces,
  search,
  toggleUrlBar,
  fullscreen,
  repaint,
  settings,
  devTools,
  addToHome,
}

/// Where a site's overflow menu sits: the app bar, or the end of the tab
/// strip while the strip is on.
enum SiteMenuPlacement { appBar, tabStrip }

/// What the menu shows for the site on screen, read when it opens.
typedef SiteMenuState = ({
  bool loading,
  bool tabsOn,
  bool fullscreen,
  bool offersShortcut,
  List<SiteMenuExtension> extensions,
});

/// An extension's action the site's menu offers, under the extension's name
/// (WEBEXT-008).
typedef SiteMenuExtension = ({String name, VoidCallback open});

/// The actions of the extensions [site]'s webview runs, each acting on it,
/// on the site's store under [isolation].
List<SiteMenuExtension> siteMenuExtensions(
  WebViewModel? site, {
  required Isolation isolation,
}) {
  final home = site?.liveExtensions;
  if (site == null || home == null) return const [];
  final library = WebExtensionLibrary.instance;
  return [
    for (final entry in library.offering(ExtensionPage.action, home: home))
      (
        name: entry.name,
        open: () => unawaited(
          library
              .open(
                ExtensionPage.action,
                extension: entry.id,
                home: home,
                store: site.storeBinding(isolation),
              )
              .then((shown) {
                if (!shown) LogTag.webExtension.info('${entry.id} not shown');
              }),
        ),
      ),
  ];
}

/// The buttons of a webview menu's top row. Each closes the menu, then acts.
typedef SiteMenuNav = ({
  VoidCallback back,

  /// Null on a screen with no home of its own, a nested one.
  VoidCallback? home,
  VoidCallback share,
  VoidCallback reload,
  VoidCallback stop,

  /// A long press on back, where the site has tabs (TAB-020).
  VoidCallback? backInNewTab,

  /// A long press on reload, where the site has tabs (TAB-010).
  VoidCallback? duplicateTab,
});

/// A site's overflow menu: back, home, share and reload in a row, then the
/// actions offered at [placement].
class SiteMenuButton extends StatelessWidget {
  const SiteMenuButton({
    super.key,
    required this.placement,
    required this.state,
    required this.nav,
    required this.onSelected,
  });

  final SiteMenuPlacement placement;
  final SiteMenuState Function() state;
  final SiteMenuNav nav;
  final ValueChanged<SiteMenuAction> onSelected;

  @override
  Widget build(BuildContext context) => BarOpener(
        builder: (barInk) => switch (placement) {
          SiteMenuPlacement.appBar => PopupMenuButton<SiteMenuAction>(
              iconColor: barInk,
              itemBuilder: _items,
              onSelected: onSelected,
            ),
          SiteMenuPlacement.tabStrip => PopupMenuButton<SiteMenuAction>(
              icon: Icon(Icons.more_vert, size: 20, color: barInk),
              padding: EdgeInsets.zero,
              tooltip: AppLocalizations.of(context).homeMenuTooltip,
              itemBuilder: _items,
              onSelected: onSelected,
            ),
        },
      );

  List<PopupMenuEntry<SiteMenuAction>> _items(BuildContext menuContext) {
    final loc = AppLocalizations.of(menuContext);
    final names = MaterialLocalizations.of(menuContext);
    final s = state();
    return [
      siteMenuNavRow(menuContext, nav: nav, loading: s.loading),
      PopupMenuDivider(),
      for (final action in SiteMenuAction.values)
        if (_entry(action, state: s, loc: loc, names: names)
            case (final icon, final label, final keys))
          PopupMenuItem(
            value: action,
            child: Row(
              children: [
                Icon(icon),
                SizedBox(width: 8),
                if (keys != null) ...[
                  Expanded(child: Text(label)),
                  SizedBox(width: Spacing.xl),
                  ShortcutKeys(keys),
                ] else
                  Flexible(child: Text(label)),
              ],
            ),
          ),
      if (s.extensions.isNotEmpty) PopupMenuDivider(),
      for (final extension in s.extensions)
        PopupMenuItem(
          onTap: extension.open,
          child: Row(
            children: [
              Icon(Icons.extension_outlined),
              SizedBox(width: 8),
              Flexible(child: Text(extension.name)),
            ],
          ),
        ),
    ];
  }

  /// Icon, label and desktop key (NAV-014) of [action] in this menu, or null
  /// where it does not offer it.
  (IconData, String, String?)? _entry(
    SiteMenuAction action, {
    required SiteMenuState state,
    required AppLocalizations loc,
    required MaterialLocalizations names,
  }) =>
      switch (action) {
        SiteMenuAction.newTab => state.tabsOn
            ? (Icons.add, loc.tabsNewTab, shortcutLabel<OpenNewTab>(names))
            : null,
        SiteMenuAction.backToWebspaces =>
          placement == SiteMenuPlacement.tabStrip
              ? (Icons.arrow_back, loc.homeBackToWebspaces, null)
              : null,
        SiteMenuAction.search =>
          (Icons.search, loc.homeFindMenu, shortcutLabel<FindInPage>(names)),
        SiteMenuAction.toggleUrlBar => AppPref.showUrlBar.value
            ? (Icons.visibility_off, loc.homeHideUrlBarMenu, null)
            : (Icons.visibility, loc.homeShowUrlBarMenu, null),
        SiteMenuAction.fullscreen => state.fullscreen
            ? (Icons.fullscreen_exit, loc.homeExitFullScreenMenu, null)
            : (Icons.fullscreen, loc.homeFullScreenMenu, null),
        // Manual escape hatch for the recurring Android blank surface
        // (BUG-001 / PAUSE-028): every automatic trigger is an enumerated
        // code path, and the user is the only one who can see a path nobody
        // enumerated. Android-only, where the nudge is not a no-op, and
        // behind developer mode: it is a diagnostic, not something to meet
        // by accident.
        SiteMenuAction.repaint =>
          hostIsAndroid && DeveloperModeService.instance.enabled
              ? (Icons.format_paint, loc.commonRepaintScreen, null)
              : null,
        SiteMenuAction.settings => (Icons.settings, loc.homeSettingsMenu, null),
        SiteMenuAction.devTools => (Icons.code, loc.homeDeveloperToolsMenu, null),
        SiteMenuAction.addToHome => state.offersShortcut
            ? (Icons.add_to_home_screen, loc.homeHomeShortcutMenu, null)
            : null,
      };
}

/// A webview menu's top row: back, home, share, and reload or stop while the
/// page is [loading]. The site menu and the nested screen's share it, so the
/// same buttons sit in the same place in both. Each is its own control to a
/// screen reader, and what a long press on one does is also its custom
/// action.
PopupMenuEntry<T> siteMenuNavRow<T>(
  BuildContext menuContext, {
  required SiteMenuNav nav,
  required bool loading,
}) {
  final loc = AppLocalizations.of(menuContext);
  final names = MaterialLocalizations.of(menuContext);

  void close(VoidCallback then) {
    Navigator.pop(menuContext);
    then();
  }

  /// [icon], offering what a long press does as [label] too.
  Widget held(IconData icon, {required String label, VoidCallback? onHold}) =>
      Semantics(
        customSemanticsActions: onHold == null
            ? null
            : {CustomSemanticsAction(label: label): () => close(onHold)},
        child: Icon(icon),
      );

  final backInNewTab = nav.backInNewTab;
  final duplicateTab = nav.duplicateTab;
  return _NavRow(
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          icon: held(Icons.arrow_back,
              label: loc.tabsBackInNewTab, onHold: backInNewTab),
          tooltip: shortcutTooltip<GoBack>(loc.homeGoBackTooltip, names: names),
          onLongPress:
              backInNewTab == null ? null : () => close(backInNewTab),
          onPressed: () => close(nav.back),
        ),
        if (nav.home case final home?)
          IconButton(
            icon: Icon(Icons.home),
            tooltip: loc.homeGoToHomeTooltip,
            onPressed: () => close(home),
          ),
        IconButton(
          icon: Icon(Icons.share),
          tooltip: loc.commonShare,
          onPressed: () => close(nav.share),
        ),
        IconButton(
          icon: held(loading ? Icons.close : Icons.refresh,
              label: loc.tabsDuplicate, onHold: duplicateTab),
          tooltip: loading
              ? loc.homeStopTooltip
              : shortcutTooltip<ReloadPage>(loc.homeRefreshTooltip,
                  names: names),
          onLongPress:
              duplicateTab == null ? null : () => close(duplicateTab),
          onPressed: () => close(loading ? nav.stop : nav.reload),
        ),
      ],
    ),
  );
}

/// A menu row that is no item of its own: unlike a [PopupMenuItem], which
/// merges what it holds into one node with one tap, the buttons it holds stay
/// apart, each with its own name and action.
class _NavRow<T> extends PopupMenuEntry<T> {
  const _NavRow({required this.child});

  final Widget child;

  @override
  double get height => kMinInteractiveDimension;

  @override
  bool represents(T? value) => false;

  @override
  State<_NavRow<T>> createState() => _NavRowState<T>();
}

class _NavRowState<T> extends State<_NavRow<T>> {
  @override
  Widget build(BuildContext context) => widget.child;
}

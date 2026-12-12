import 'package:flutter/material.dart';

import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/add_site.dart' show UnifiedFaviconImage;
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/tab_count_pill.dart';
import 'package:webspace/web_view_model.dart';

/// The sidebar's icon: Flutter's `view_sidebar` draws its panel on the
/// right, so it is mirrored to show it on the left, where the sidebar is.
class SidebarIcon extends StatelessWidget {
  const SidebarIcon({super.key, this.size});

  final double? size;

  @override
  Widget build(BuildContext context) => Transform.flip(
    flipX: true,
    child: Icon(Icons.view_sidebar_outlined, size: size),
  );
}

/// The sidebar collapsed: one icon per site with its tab count, the site on
/// screen with a stripe per tab, its expand button on top and its cross at
/// the bottom. A tap anywhere no control takes expands it.
class SidebarRail extends StatelessWidget {
  const SidebarRail({
    super.key,
    required this.sites,
    required this.current,
    required this.width,
    required this.onOpen,
    required this.onOpenTab,
    required this.onExpand,
    required this.onHide,
  });

  final List<WebViewModel> sites;
  final WebViewModel? current;
  final double width;
  final ValueChanged<WebViewModel> onOpen;
  final void Function(WebViewModel site, {required TabId tabId}) onOpenTab;
  final VoidCallback onExpand;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onExpand,
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: Chrome.bar(isDark: isDark),
          border: BorderDirectional(
            end: BorderSide(
              color: Chrome.hairline(isDark: isDark),
              width: Chrome.hairlineWidth,
            ),
          ),
        ),
        // Beside the app bar it reaches the status bar, which its colour
        // fills.
        child: SafeArea(
          bottom: false,
          child: Column(
          children: [
            IconButton(
              tooltip: loc.sidebarExpand,
              color: scheme.primary,
              icon: const SidebarIcon(),
              onPressed: onExpand,
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
                children: [
                  for (final site in sites) ...[
                    _RailSite(
                      site: site,
                      on: identical(site, current),
                      onOpen: () => onOpen(site),
                    ),
                    if (identical(site, current) &&
                        site.effectiveTabsEnabled &&
                        site.tabs.length > 1)
                      _Stripes(site: site, onOpenTab: onOpenTab),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: loc.sidebarHide,
              icon: const Icon(Icons.close),
              onPressed: onHide,
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _RailSite extends StatelessWidget {
  const _RailSite({required this.site, required this.on, required this.onOpen});

  final WebViewModel site;
  final bool on;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = site.effectiveTabsEnabled ? site.tabs.length : 1;
    final square = BorderRadius.circular(Radii.lg);
    return Center(
      child: Tooltip(
        message: site.getDisplayName(),
        // Drawn a 40 square, pressed across a whole tap target (A11Y-014):
        // the ink sits over the drawing on a clear Material, and the count
        // over both, outside the square's border.
        child: SizedBox.square(
          dimension: TapTargets.compact,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Material(
                color: on ? scheme.secondaryContainer : scheme.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: square,
                  side: BorderSide(
                    color: on ? scheme.accentIndicator : scheme.outlineVariant,
                    width: on ? 1.5 : Chrome.hairlineWidth,
                  ),
                ),
                child: SizedBox.square(
                  dimension: 40,
                  child: Center(
                    child: UnifiedFaviconImage.site(site, size: 22),
                  ),
                ),
              ),
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onOpen, borderRadius: square),
                ),
              ),
              if (count > 1)
                PositionedDirectional(
                  top: -1,
                  end: -1,
                  child: IgnorePointer(
                    child: TabCountPill(count: count, active: on),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A stripe per tab of the site on screen, the active one dark; a tap opens
/// that tab.
class _Stripes extends StatelessWidget {
  const _Stripes({required this.site, required this.onOpenTab});

  final WebViewModel site;
  final void Function(WebViewModel site, {required TabId tabId}) onOpenTab;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        for (final row in TabLifecycleEngine.treeOrder(site.tabs))
          Tooltip(
            message: row.tab.title?.isNotEmpty == true
                ? row.tab.title!
                : row.tab.url,
            child: InkWell(
              onTap: () => onOpenTab(site, tabId: row.tab.id),
              // Drawn a stripe, pressed as a whole tap target (A11Y-014).
              child: SizedBox.square(
                dimension: TapTargets.compact,
                child: Center(
                  child: Container(
                  width: 24,
                  height: 6,
                  decoration: BoxDecoration(
                    color: row.tab.id == site.activeTabId
                        ? scheme.accentIndicator
                        : scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(Radii.sm),
                  ),
                ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

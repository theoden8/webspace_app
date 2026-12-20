import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webspace/services/container_names.dart';
import 'package:webspace/settings/site_ids.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/outbound_http_types.dart'
    show OutboundProxy, resolveEffectiveProxy;
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/services/proxy_library.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/webview_proxy.dart'
    show PlatformInfo;
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/container_mark.dart';
import 'package:webspace/widgets/proxy_choice_dropdown.dart'
    show
        gatewayLabel,
        libraryProblemLabel,
        routeLabel,
        savedProxyLabel,
        torRouteLabel;
import 'package:webspace/widgets/proxy_status_indicator.dart';
import 'package:webspace/widgets/proxy_switch_sheet.dart';

/// Where the page's cookies, logins and site data live.
enum SiteContainerKind {
  /// The site's own native container, apart from every other site.
  own,

  /// A temporary store, thrown away when the webview closes (incognito on
  /// iOS, macOS and Linux).
  ephemeral,

  /// The one store every site shares, with cookies swapped per site (the
  /// legacy engine).
  shared,
}

/// What the site info sheet shows about the page on screen.
class SiteInfo {
  const SiteInfo({
    required this.siteName,
    required this.pageUrl,
    required this.containerId,
    required this.incognito,
    this.proxy,
    this.siteId,
    this.tabOf,
    this.openedFrom,
    this.containerColor,
    this.proxySwitch,
  });

  /// The site the page runs as: its settings, identity and container.
  final String siteName;
  final String pageUrl;

  /// The site whose tab list holds the page, when it runs as another site
  /// (a hosted tab, LIR-018).
  final String? tabOf;

  /// The site on screen when this nested screen opened, when it runs as
  /// another site (a routed link, LIR-015).
  final String? openedFrom;

  /// The native container the webview binds, from `containerIdFor`; null when
  /// it binds none.
  final ContainerName? containerId;
  final bool incognito;

  /// The container's colour as a palette index (TAB-018), or null where the
  /// page has no container of its own to mark.
  final int? containerColor;

  /// The site's proxy as configured, or null where the platform binds no
  /// proxy to a site (PROXY-006), in which case the sheet says nothing
  /// about the route.
  final UserProxySettings? proxy;

  /// The Tor stream-isolation tag, so a Tor route is checked on the site's
  /// own circuit.
  final SiteId? siteId;

  /// How the Connection row switches the site's route, or null where it
  /// only names it: a nested screen, a hosted tab, a kiosk shell
  /// (PROXY-035).
  final ProxySwitch? proxySwitch;

  SiteContainerKind get containerKind {
    if (containerId != null) return SiteContainerKind.own;
    if (incognito) return SiteContainerKind.ephemeral;
    return SiteContainerKind.shared;
  }
}

/// The sheet for [site]'s slot, which binds the container of the site it
/// runs as (LIR-018): the inputs are that site's, read the way the factory
/// binds, so the sheet names the container the page uses (NAV-011).
Future<void> showSiteInfoFor(
  BuildContext context, {
  required WebViewModel site,
  required Isolation isolation,
  required ProxySwitch? proxySwitch,
}) {
  final id = site.runningIdentity;
  return showSiteInfoSheet(
    context,
    info: SiteInfo(
      siteName: id.getDisplayName(),
      tabOf: identical(id, site) ? null : site.getDisplayName(),
      pageUrl: site.currentUrl,
      proxy: PlatformInfo.isProxySupported ? id.proxySettings : null,
      siteId: id.siteId,
      containerId: id.boundContainerId(isolation),
      incognito: id.effectiveIncognito,
      containerColor: isolation is Containers ? id.drawnContainerColor : null,
      // A hosted tab runs as another site, whose route is that site's to
      // change.
      proxySwitch: identical(id, site) ? proxySwitch : null,
    ),
  );
}

Future<void> showSiteInfoSheet(BuildContext context,
        {required SiteInfo info}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SiteInfoSheet(info: info),
    );

/// Which of the user's sites the page on screen runs as, and which container
/// holds its data. A nested screen opened by a link runs as the site that
/// opened it, or as the site outbound routing picked, and nothing else on
/// screen says which.
class SiteInfoSheet extends StatelessWidget {
  const SiteInfoSheet({super.key, required this.info});

  final SiteInfo info;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final tabOf = info.tabOf;
    final openedFrom = info.openedFrom;
    final container = switch (info.containerKind) {
      SiteContainerKind.own => loc.siteInfoContainerOf(info.siteName),
      SiteContainerKind.ephemeral => loc.siteInfoContainerEphemeral,
      SiteContainerKind.shared => loc.siteInfoContainerShared,
    };
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(0, 0, 0, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(loc.siteInfoTitle, style: theme.textTheme.titleLarge),
            ),
            _InfoRow(
              icon: Icons.public,
              label: loc.siteInfoSite,
              value: info.siteName,
            ),
            if (tabOf != null && tabOf != info.siteName)
              _InfoRow(
                icon: Icons.tab_outlined,
                label: loc.siteInfoTabOf,
                value: tabOf,
              ),
            if (openedFrom != null && openedFrom != info.siteName)
              _InfoRow(
                icon: Icons.subdirectory_arrow_right,
                label: loc.siteInfoOpenedFrom,
                value: openedFrom,
              ),
            _InfoRow(
              icon: Icons.link,
              label: loc.siteInfoPage,
              value: info.pageUrl,
            ),
            _InfoRow(
              icon: Icons.inventory_2_outlined,
              label: loc.siteInfoContainer,
              value: container,
              detail: info.containerId,
              status: switch (info.containerColor) {
                final index? => ContainerDot(index, size: Spacing.md),
                null => null,
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: Text(
                loc.siteInfoContainerExplanation,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
            if (info.proxy != null) ...[
              const SizedBox(height: 8),
              _connection(
                context,
                configured: info.proxy!,
                siteId: info.siteId,
                siteName: info.siteName,
                proxySwitch: info.proxySwitch,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Which route the site's traffic takes, and whether that route answers
/// (PROXY-031).
Widget _connection(
  BuildContext context, {
  required UserProxySettings configured,
  required SiteId? siteId,
  required String siteName,
  required ProxySwitch? proxySwitch,
}) {
  final loc = AppLocalizations.of(context);
  final route = switch (siteId) {
    final site? => resolveEffectiveProxy(configured, siteId: site),
    null => OutboundProxy.ofApp(configured).resolved,
  };
  final uses = configured.type == ProxyType.DEFAULT
      ? GlobalOutboundProxy.current
      : configured;
  final problem = resolveLibrary(uses).problem;
  final problemLabel = problem == LibraryProblem.none
      ? null
      : libraryProblemLabel(loc, problem: problem);
  final address = switch (route.type) {
    ProxyType.DEFAULT || ProxyType.SAVED || ProxyType.GATEWAY => null,
    ProxyType.TOR => torRouteLabel(loc),
    _ => routeLabel(route),
  };
  final String value;
  if (route.type == ProxyType.DEFAULT) {
    value = loc.siteInfoConnectionDirect;
  } else if (configured.type == ProxyType.DEFAULT) {
    value = loc.networkSummaryAppProxy;
  } else if (problemLabel != null) {
    value = problemLabel;
  } else if (configured.type == ProxyType.SAVED) {
    value = savedProxyLabel(ProxyLibrary.proxy(configured.savedProxyId)!);
  } else if (configured.type == ProxyType.GATEWAY) {
    value = gatewayLabel(ProxyLibrary.gateway(configured.gatewayId)!);
  } else {
    value = address ?? route.type.name;
  }
  return _InfoRow(
    icon: Icons.vpn_lock_outlined,
    label: loc.siteInfoConnection,
    value: value,
    detail: value == address ? null : address,
    status: route.type == ProxyType.DEFAULT
        ? null
        : ProxyStatusIndicator(proxy: route, problem: problemLabel),
    onTap: switch ((proxySwitch, siteId)) {
      (final to?, final site?) => () {
          Navigator.pop(context);
          unawaited(showProxySwitch(
            context,
            siteName: siteName,
            siteId: site,
            configured: configured,
            to: to,
          ));
        },
      _ => null,
    },
    onTapHint: loc.siteInfoConnectionSwitch,
  );
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.detail,
    this.status,
    this.onTap,
    this.onTapHint,
  });

  /// Makes the row a button, with a trailing mark that says so.
  final VoidCallback? onTap;

  /// What a tap does, as a screen reader and the mark's tooltip say it.
  final String? onTapHint;

  final IconData icon;
  final String label;
  final String value;

  /// A technical identifier under the value, selectable so it can be matched
  /// against logs.
  final String? detail;

  final Widget? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final detail = this.detail;
    final detailStyle = theme.textTheme.bodySmall?.copyWith(
      color: muted,
      fontFamily: 'monospace',
    );
    final hint = onTapHint;
    // Selectable text takes the taps a button row needs.
    final tappable = onTap != null;
    return ListTile(
      onTap: onTap,
      leading: Icon(icon, color: muted),
      trailing: tappable
          ? Tooltip(
              message: hint ?? '',
              child: Icon(Icons.unfold_more, color: muted),
            )
          : null,
      title: Text(label,
          style: theme.textTheme.labelMedium?.copyWith(color: muted)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tappable)
            Text(value, style: theme.textTheme.bodyLarge)
          else
            SelectableText(value, style: theme.textTheme.bodyLarge),
          if (detail != null)
            if (tappable)
              Text(detail, style: detailStyle)
            else
              SelectableText(detail, style: detailStyle),
          ?status,
        ],
      ),
    );
  }
}

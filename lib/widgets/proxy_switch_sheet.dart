import 'dart:async';

import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/outbound_http_types.dart'
    show resolveEffectiveProxy;
import 'package:webspace/services/proxy_library.dart';
import 'package:webspace/services/tor_service.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/proxy_choice_dropdown.dart';
import 'package:webspace/widgets/proxy_status_indicator.dart';

/// What the site info sheet's Connection row needs to switch the site's route
/// (PROXY-035): a pick, which the page applies as a settings save applies a
/// proxy, and the way into the site's settings for anything the list does
/// not offer.
typedef ProxySwitch = ({
  Future<void> Function(ProxyChoice choice) pick,
  VoidCallback openSettings,
});

/// One route the switch offers, and whether it is the site's now.
typedef ProxySwitchOption = ({ProxyChoice choice, bool selected});

/// The routes the switch offers a site stored as [configured]: the app-wide
/// proxy, every saved proxy, Tor where it is offered, and the site's own
/// setting when it is none of these (a saved gateway, a typed proxy, a saved
/// proxy since deleted), so the list always shows what the site has.
List<ProxySwitchOption> proxySwitchOptions({
  required UserProxySettings configured,
  required ProxyLibraryData library,
  required bool torAvailable,
}) {
  final choices = <ProxyChoice>[
    const ProxyChoice(ProxyType.DEFAULT),
    for (final p in library.proxies)
      ProxyChoice(ProxyType.SAVED, savedProxyId: p.id),
    if (configured.type == ProxyType.SAVED &&
        library.proxy(configured.savedProxyId) == null)
      ProxyChoice(ProxyType.SAVED, savedProxyId: configured.savedProxyId),
    if (torAvailable || configured.type == ProxyType.TOR)
      const ProxyChoice(ProxyType.TOR),
    if (configured.type case ProxyType.GATEWAY)
      ProxyChoice(ProxyType.GATEWAY, gatewayId: configured.gatewayId),
    if (configured.type
        case ProxyType.HTTP || ProxyType.HTTPS || ProxyType.SOCKS5)
      ProxyChoice(configured.type),
  ];
  return [for (final c in choices) (choice: c, selected: c.names(configured))];
}

extension on ProxyChoice {
  /// Whether this is the route [configured] stores.
  bool names(UserProxySettings configured) =>
      type == configured.type &&
      switch (type) {
        ProxyType.SAVED => savedProxyId == configured.savedProxyId,
        ProxyType.GATEWAY => gatewayId == configured.gatewayId,
        ProxyType.DEFAULT ||
        ProxyType.TOR ||
        ProxyType.HTTP ||
        ProxyType.HTTPS ||
        ProxyType.SOCKS5 => true,
      };
}

Future<void> showProxySwitch(
  BuildContext context, {
  required String siteName,
  required SiteId siteId,
  required UserProxySettings configured,
  required ProxySwitch to,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => ProxySwitchSheet(
    siteName: siteName,
    siteId: siteId,
    configured: configured,
    to: to,
  ),
);

/// The routes a site can switch to from its info sheet, each with whether it
/// answers (PROXY-031, PROXY-035). A pick closes the sheet, then applies.
class ProxySwitchSheet extends StatelessWidget {
  const ProxySwitchSheet({
    super.key,
    required this.siteName,
    required this.siteId,
    required this.configured,
    required this.to,
    this.library,
  });

  final String siteName;

  /// The site whose own Tor circuit a Tor route is checked on.
  final SiteId siteId;

  /// The site's stored route.
  final UserProxySettings configured;
  final ProxySwitch to;

  /// Defaults to the app's library.
  final ProxyLibraryData? library;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final options = proxySwitchOptions(
      configured: configured,
      library: library ?? ProxyLibrary.data,
      torAvailable: TorService.instance.offered,
    );
    final selected = options.indexWhere((o) => o.selected);

    void close(VoidCallback then) {
      Navigator.pop(context);
      then();
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: Spacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Spacing.xl,
                0,
                Spacing.xl,
                Spacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    loc.siteInfoConnection,
                    style: theme.textTheme.titleLarge,
                  ),
                  Text(
                    loc.proxySwitchReloads(siteName),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            RadioGroup<int>(
              groupValue: selected < 0 ? null : selected,
              onChanged: (i) {
                if (i == null || i == selected) return;
                close(() => unawaited(to.pick(options[i].choice)));
              },
              child: Column(
                children: [
                  for (final (i, option) in options.indexed)
                    _option(context, index: i, choice: option.choice),
                ],
              ),
            ),
            const Divider(indent: Spacing.lg, endIndent: Spacing.lg),
            ListTile(
              leading: const Icon(Icons.settings),
              title: Text(loc.homeSettingsMenu),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => close(to.openSettings),
            ),
          ],
        ),
      ),
    );
  }

  Widget _option(
    BuildContext context, {
    required int index,
    required ProxyChoice choice,
  }) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final route = switch (choice.type) {
      ProxyType.SAVED => UserProxySettings(
        type: ProxyType.SAVED,
        savedProxyId: choice.savedProxyId,
      ),
      ProxyType.GATEWAY ||
      ProxyType.HTTP ||
      ProxyType.HTTPS ||
      ProxyType.SOCKS5 => configured,
      ProxyType.DEFAULT || ProxyType.TOR => null,
    };
    final problem = route == null
        ? LibraryProblem.none
        : resolveLibrary(route).problem;
    final problemLabel = problem == LibraryProblem.none
        ? null
        : libraryProblemLabel(loc, problem: problem);
    final String title = switch (choice.type) {
      ProxyType.DEFAULT => loc.networkSummaryAppProxy,
      ProxyType.TOR => torRouteLabel(loc),
      ProxyType.SAVED ||
      ProxyType.GATEWAY => libraryRouteLabel(loc, route: route!),
      ProxyType.HTTP ||
      ProxyType.HTTPS ||
      ProxyType.SOCKS5 => routeLabel(configured),
    };
    final detail = switch (choice.type) {
      ProxyType.DEFAULT => _appWideLabel(loc),
      ProxyType.SAVED || ProxyType.GATEWAY when problemLabel == null =>
        routeLabel(resolveLibraryProxy(route!)),
      _ => null,
    };
    return RadioListTile<int>(
      value: index,
      title: Text(title),
      subtitle: switch ((detail, route)) {
        (null, null) => null,
        _ => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (detail != null)
              Text(
                detail,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  fontFamily: choice.type == ProxyType.DEFAULT
                      ? null
                      : 'monospace',
                ),
              ),
            if (route != null)
              ProxyStatusIndicator(
                proxy: resolveEffectiveProxy(route, siteId: siteId),
                problem: problemLabel,
              ),
          ],
        ),
      },
    );
  }
}

/// Where the app-wide proxy sends a site that follows it.
String _appWideLabel(AppLocalizations loc) {
  final global = GlobalOutboundProxy.current;
  return switch (global.type) {
    ProxyType.DEFAULT => loc.siteInfoConnectionDirect,
    ProxyType.SAVED ||
    ProxyType.GATEWAY => libraryRouteLabel(loc, route: global),
    ProxyType.TOR => torRouteLabel(loc),
    ProxyType.HTTP || ProxyType.HTTPS || ProxyType.SOCKS5 => routeLabel(global),
  };
}

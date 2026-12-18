import 'package:flutter/material.dart';
import 'package:webspace/theme/design_tokens.dart';

/// How tall the home's sites are above its webspaces, out of [available]:
/// all of both where they fit, else each its share of what the two hold,
/// the sites between a third and two thirds of the home, and a part shorter
/// than its share leaving the rest to the other (WEBSPACE-022). Unmeasured
/// ([sites] or [webspaces] null), the sites take two thirds.
double homeSitesHeight({
  required double available,
  required double? sites,
  required double? webspaces,
}) {
  if (sites == null || webspaces == null) {
    return available * LibraryStyle.homeSitesShare;
  }
  if (sites + webspaces <= available) return sites;
  final share = (sites / (sites + webspaces)).clamp(
    LibraryStyle.homeSitesShareMin,
    LibraryStyle.homeSitesShare,
  );
  final height = available * share;
  if (sites < height) return sites;
  if (webspaces < available - height) return available - webspaces;
  return height;
}

/// The library home's sites and webspaces, each scrolling apart: the sites
/// above, as much of the home as [homeSitesHeight] gives them, or to the
/// left, two thirds of its width, in landscape (WEBSPACE-022).
class HomeSplit extends StatefulWidget {
  const HomeSplit({super.key, required this.sites, required this.webspaces});

  /// The sites in [room], as tall as they are where they [shrink], never
  /// taller than [room].
  final Widget Function({required Size room, required bool shrink}) sites;

  /// The webspaces in [room], as tall as they are where they [shrink].
  final Widget Function({required Size room, required bool shrink}) webspaces;

  @override
  State<HomeSplit> createState() => _HomeSplitState();
}

class _HomeSplitState extends State<HomeSplit> {
  double? _sites;
  double? _webspaces;

  /// How tall a part's content is, as its scroll view measured it.
  bool _measured(
    ScrollMetricsNotification notification, {
    required void Function(double) into,
  }) {
    final metrics = notification.metrics;
    final content = metrics.maxScrollExtent + metrics.viewportDimension;
    into(content);
    return false;
  }

  void _sitesAre(double content) {
    if (_sites == content) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _sites = content);
    });
  }

  void _webspacesAre(double content) {
    if (_webspaces == content) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _webspaces = content);
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final whole = constraints.biggest;
      final line = Theme.of(context).colorScheme.outlineVariant;
      if (whole.width > whole.height) {
        final sitesWidth = whole.width * LibraryStyle.homeSitesShare;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: sitesWidth,
              child: widget.sites(
                room: Size(sitesWidth, whole.height),
                shrink: false,
              ),
            ),
            VerticalDivider(width: 1, color: line),
            Expanded(
              child: widget.webspaces(
                room: Size(whole.width - sitesWidth - 1, whole.height),
                shrink: false,
              ),
            ),
          ],
        );
      }
      final available = whole.height - 1;
      final sitesHeight = homeSitesHeight(
        available: available,
        sites: _sites,
        webspaces: _webspaces,
      );
      // Each part is laid out for its most, so what it holds, which the
      // split follows, does not move with the split.
      return Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: sitesHeight),
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (n) => _measured(n, into: _sitesAre),
              child: widget.sites(
                room: Size(
                  whole.width,
                  available * LibraryStyle.homeSitesShare,
                ),
                shrink: true,
              ),
            ),
          ),
          Divider(height: 1, color: line),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: available - sitesHeight),
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (n) => _measured(n, into: _webspacesAre),
              child: widget.webspaces(
                room: Size(
                  whole.width,
                  available * (1 - LibraryStyle.homeSitesShareMin),
                ),
                shrink: true,
              ),
            ),
          ),
        ],
      );
    },
  );
}

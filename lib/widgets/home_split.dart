import 'package:flutter/material.dart';
import 'package:webspace/theme/design_tokens.dart';

/// The library home's sites and webspaces, each scrolling apart: the sites
/// above, or to the left in landscape, taking most of the room at most, and
/// the line between them dragged to give either more (WEBSPACE-022).
class HomeSplit extends StatefulWidget {
  const HomeSplit({super.key, required this.sites, required this.webspaces});

  /// The sites in [room], as tall as they are where they [shrink], never
  /// taller than [room].
  final Widget Function({required Size room, required bool shrink}) sites;

  /// The webspaces in [room].
  final Widget Function({required Size room}) webspaces;

  @override
  State<HomeSplit> createState() => _HomeSplitState();
}

class _HomeSplitState extends State<HomeSplit> {
  final _sites = GlobalKey();
  double _share = LibraryStyle.homeSitesShare;

  /// The line moved down [by] on a home [extent] tall, from where the
  /// sites end now: a list shorter than its share has nothing more to show.
  void _drag(double by, {required double extent}) {
    final box = _sites.currentContext?.findRenderObject();
    if (box is! RenderBox || extent <= 0) return;
    final ends = box.size.height;
    if (by > 0 && ends < extent * _share) return;
    setState(() {
      _share = ((ends + by) / extent).clamp(
        LibraryStyle.homeSitesShareMin,
        LibraryStyle.homeSitesShareMax,
      );
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final whole = constraints.biggest;
      if (whole.width > whole.height) {
        final sitesWidth = whole.width * _share;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              key: _sites,
              width: sitesWidth,
              child: widget.sites(
                room: Size(sitesWidth, whole.height),
                shrink: false,
              ),
            ),
            _Line(
              axis: Axis.vertical,
              onDrag: (by) => setState(() {
                _share = ((sitesWidth + by) / whole.width).clamp(
                  LibraryStyle.homeSitesShareMin,
                  LibraryStyle.homeSitesShareMax,
                );
              }),
            ),
            Expanded(
              child: widget.webspaces(
                room: Size(
                  whole.width - sitesWidth - LibraryStyle.homeSplitLine,
                  whole.height,
                ),
              ),
            ),
          ],
        );
      }
      final sitesHeight = whole.height * _share;
      return Column(
        children: [
          ConstrainedBox(
            key: _sites,
            constraints: BoxConstraints(maxHeight: sitesHeight),
            child: widget.sites(
              room: Size(whole.width, sitesHeight),
              shrink: true,
            ),
          ),
          _Line(
            axis: Axis.horizontal,
            onDrag: (by) => _drag(by, extent: whole.height),
          ),
          Expanded(
            child: widget.webspaces(
              room: Size(
                whole.width,
                whole.height - sitesHeight - LibraryStyle.homeSplitLine,
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// The line between the two parts, running along [axis], with a grip a
/// finger or a pointer drags across it.
class _Line extends StatelessWidget {
  const _Line({required this.axis, required this.onDrag});

  final Axis axis;
  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final along = axis == Axis.horizontal;
    final grip = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.outline,
        borderRadius: BorderRadius.circular(Radii.xl),
      ),
      child: SizedBox(
        width: along ? Spacing.xl : Spacing.xs,
        height: along ? Spacing.xs : Spacing.xl,
      ),
    );
    return MouseRegion(
      cursor: along
          ? SystemMouseCursors.resizeRow
          : SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: const Key('home-split-line'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: along ? (d) => onDrag(d.delta.dy) : null,
        onHorizontalDragUpdate: along ? null : (d) => onDrag(d.delta.dx),
        child: SizedBox(
          width: along ? double.infinity : LibraryStyle.homeSplitLine,
          height: along ? LibraryStyle.homeSplitLine : double.infinity,
          child: Stack(
            alignment: Alignment.center,
            children: [
              along
                  ? Divider(height: 1, color: colors.outlineVariant)
                  : VerticalDivider(width: 1, color: colors.outlineVariant),
              grip,
            ],
          ),
        ),
      ),
    );
  }
}

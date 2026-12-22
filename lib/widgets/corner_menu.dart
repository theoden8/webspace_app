import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/widgets/drawer_grid.dart';

/// The three dots at the top right of a drawer entry (a site or a webspace)
/// that open its menu, so a hold on the entry only moves it (WEBSPACE-023).
class CornerMenu extends StatelessWidget {
  const CornerMenu({super.key, required this.onMenu});

  /// The entry's menu, at a global position by the dots.
  final ValueChanged<Offset> onMenu;

  /// Whether an entry laid out in [size] has room for the dots' 48 target
  /// beside its icon (A11Y-014): beside the row's icon in a wide entry, or
  /// on either side of the centred one in an entry three targets across. A
  /// narrower one has none; its hold and right-click open the same menu.
  static bool fits(Size size) =>
      DrawerGrid.isWide(size) || size.width >= 3 * kMinInteractiveDimension;

  /// [entry] with the dots over its top right corner where they fit.
  static Widget over(
    Widget entry, {
    required Size size,
    required ValueChanged<Offset>? onMenu,
  }) => switch (onMenu) {
    final menu? when fits(size) => Stack(
      fit: StackFit.expand,
      children: [
        entry,
        Positioned(top: 0, right: 0, child: CornerMenu(onMenu: menu)),
      ],
    ),
    _ => entry,
  };

  @override
  Widget build(BuildContext context) {
    void open() {
      final box = context.findRenderObject()! as RenderBox;
      onMenu(box.localToGlobal(Offset(box.size.width - 8, 8)));
    }

    return Semantics(
      button: true,
      label: AppLocalizations.of(context).homeMenuTooltip,
      onTap: open,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: SizedBox.square(
          dimension: kMinInteractiveDimension,
          child: Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.all(6.0),
              child: Icon(
                Icons.more_vert,
                size: 16,
                color: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withAlpha(150),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

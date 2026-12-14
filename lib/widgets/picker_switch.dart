import 'package:flutter/material.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/theme/design_tokens.dart';

/// How the webspaces last came in or went: from the selector they drop down
/// and fold back up into it; the way back slides, as going back a level does.
enum PickerMove {
  drop,
  slide,
}

/// The sites, or the webspaces standing in for them while the selector has
/// them open: the one moves out as the other moves in, or, while motion is
/// reduced, replaces it at once.
class PickerSwitch extends StatelessWidget {
  const PickerSwitch({
    super.key,
    required this.move,
    required this.picker,
    required this.sites,
  });

  final PickerMove move;

  /// Null shows the sites.
  final Widget? picker;
  final Widget sites;

  static const _pickerKey = ValueKey('picker');
  static const _sitesKey = ValueKey('sites');

  @override
  Widget build(BuildContext context) {
    final full = switch (move) {
      PickerMove.drop => Motion.pickerDrop,
      PickerMove.slide => Motion.pickerSlide,
    };
    return AnimatedSwitcher(
      duration: ReducedMotion.duration(context, full: full),
      switchInCurve: Easing.emphasizedDecelerate,
      switchOutCurve: Easing.emphasizedAccelerate,
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) => _moving(
        child,
        animation: animation,
        move: move,
        isPicker: child.key == _pickerKey,
      ),
      child: switch (picker) {
        final p? => KeyedSubtree(key: _pickerKey, child: p),
        null => KeyedSubtree(key: _sitesKey, child: sites),
      },
    );
  }

  /// An outgoing child runs [animation] backwards, so each one says where
  /// it rests away from view and the switcher takes it there and back.
  static Widget _moving(
    Widget child, {
    required Animation<double> animation,
    required PickerMove move,
    required bool isPicker,
  }) {
    final faded = FadeTransition(opacity: animation, child: child);
    return switch ((move, isPicker)) {
      (PickerMove.drop, true) => SlideTransition(
          position: Tween(begin: const Offset(0, -0.06), end: Offset.zero)
              .animate(animation),
          child: ScaleTransition(
            alignment: Alignment.topCenter,
            scale: Tween(begin: 0.94, end: 1.0).animate(animation),
            child: faded,
          ),
        ),
      (PickerMove.drop, false) => ScaleTransition(
          scale: Tween(begin: 0.97, end: 1.0).animate(animation),
          child: faded,
        ),
      (PickerMove.slide, true) => SlideTransition(
          position: Tween(begin: const Offset(0.3, 0), end: Offset.zero)
              .animate(animation),
          child: faded,
        ),
      (PickerMove.slide, false) => SlideTransition(
          position: Tween(begin: const Offset(-0.3, 0), end: Offset.zero)
              .animate(animation),
          child: faded,
        ),
    };
  }
}

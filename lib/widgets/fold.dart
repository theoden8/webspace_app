import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/theme/design_tokens.dart';

/// What opens under a heading (TAB-034): it grows out from under the heading
/// as it opens and shrinks back into it as it closes, or comes and goes at
/// once while motion is reduced (A11Y-011). Closed and still, its child is
/// not built.
class Fold extends StatefulWidget {
  const Fold({super.key, required this.open, required this.child});

  final bool open;
  final Widget child;

  @override
  State<Fold> createState() => _FoldState();
}

class _FoldState extends State<Fold> with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: Motion.fold,
    value: widget.open ? 1 : 0,
  );
  late final Animation<double> _size = CurvedAnimation(
    parent: _motion,
    curve: Easing.emphasizedDecelerate,
    reverseCurve: Easing.emphasizedAccelerate,
  );

  @override
  void didUpdateWidget(Fold old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    _motion.duration = ReducedMotion.duration(context, full: Motion.fold);
    if (widget.open) {
      unawaited(_motion.forward());
    } else {
      unawaited(_motion.reverse());
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _motion,
        child: widget.child,
        // Read by value: the last tick notifies before the status changes.
        builder: (context, child) => _motion.value == 0
            ? const SizedBox.shrink()
            : _motion.value == 1
                ? child!
                : ClipRect(
                    child: Align(
                      alignment: Alignment.topCenter,
                      heightFactor: _size.value,
                      child: FadeTransition(opacity: _motion, child: child),
                    ),
                  ),
      );
}

import 'package:flutter/material.dart';

/// A control on a bar that opens a surface of its own (a menu, a sheet): the
/// control takes the bar's ink, given to [builder], and what it opens takes
/// the app's icon colours, since a route copies the themes above its opener
/// and a tinted bar's ink is for the bar alone (PWA-002).
class BarOpener extends StatelessWidget {
  const BarOpener({super.key, required this.builder});

  final Widget Function(Color? barInk) builder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return IconTheme(
      data: theme.iconTheme,
      child: IconButtonTheme(
        data: theme.iconButtonTheme,
        child: builder(IconTheme.of(context).color),
      ),
    );
  }
}

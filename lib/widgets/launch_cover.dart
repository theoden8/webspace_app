import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webspace/theme/design_tokens.dart';

/// A site's launch colour over its webview until its first page shows, as an
/// installed web app opens on its manifest's background (PWA-007). Its owner
/// takes it away once a page shows; it goes by itself after
/// [Motion.launchCover], so a load that fails or stalls is never hidden.
/// Neither touch nor a screen reader meets it.
class LaunchCover extends StatefulWidget {
  const LaunchCover({super.key, required this.color});

  final Color color;

  @override
  State<LaunchCover> createState() => _LaunchCoverState();
}

class _LaunchCoverState extends State<LaunchCover> {
  late final Timer _cap;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _cap = Timer(Motion.launchCover, () {
      if (mounted) setState(() => _expired = true);
    });
  }

  @override
  void dispose() {
    _cap.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _expired
      ? const SizedBox.shrink()
      : IgnorePointer(
          child: ExcludeSemantics(child: ColoredBox(color: widget.color)),
        );
}

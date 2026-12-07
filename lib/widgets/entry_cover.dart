import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webspace/services/background_log.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/shortcut_service.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/launch_zoom.dart';

/// A plain surface over the page while the app is entered from outside it,
/// so neither the webspace list nor the site the app was left on is seen on
/// the way to the screen it was entered for (HS-006). A launch starts
/// covered: until the restore has read the shortcut, it does not know
/// whether one names a site.
class EntryCover {
  /// Covered until [until], the launch's end, whatever it decided.
  EntryCover({
    required this.card,
    required this.shown,
    required Future<Object?> until,
  }) {
    unawaited(until.then((_) => _lift(why: 'the launch ended')));
    _drawn();
  }

  static void _note(String step) =>
      BackgroundLog.instance.record(LogTag.shortcut, message: 'Entry cover: $step');

  /// Once the frame with the cover is on screen, the native one iOS raised
  /// for a pending launch is no longer needed.
  void _drawn() => unawaited(ShortcutService.launchCovered());

  /// The library's card a site's entry runs under; null in the legacy design.
  final LaunchZoomState? Function() card;

  /// The site on screen.
  final WebViewModel? Function() shown;

  final _covering = ValueNotifier(true);
  Timer? _cap;
  int _decision = 0;
  bool _disposed = false;

  /// The launch knows its screen: the list shows at once, a [site] once its
  /// activation ends ([lift]), and no later than [Motion.launchHold] after
  /// the cover is first drawn, as a switch whose platform call is slow shows
  /// as it is. iOS hands a warm shortcut over while the app is still in the
  /// background, where timers run and frames do not.
  void decided(WebViewModel? site) {
    if (site == null) return _lift(why: 'the launch opens no site');
    _cap?.cancel();
    final decision = ++_decision;
    unawaited(WidgetsBinding.instance.endOfFrame.then((_) {
      if (decision != _decision || _disposed) return;
      _note('first frame drawn, cap starts');
      _cap = Timer(Motion.launchHold, () => _lift(why: 'its cap ran out'));
    }));
  }

  void lift() => _lift(why: 'asked');

  void _lift({required String why}) {
    _decision++;
    _cap?.cancel();
    if (_disposed) return;
    if (_covering.value) _note('lifted, $why');
    _covering.value = false;
  }

  /// Runs [show], which puts [site] on screen, covered until it ends.
  Future<void> over(
    WebViewModel site, {
    required Future<void> Function() show,
  }) async {
    BackgroundLog.instance.record(LogTag.shortcut,
        message: 'Entry cover: up, frames '
            '${WidgetsBinding.instance.framesEnabled ? 'on' : 'off'}, '
            '${card() == null ? 'no card' : 'under the card'}',
        sensitive: 'Entry cover up for "${site.name}", on screen: '
            '"${shown()?.name}"');
    _covering.value = true;
    _drawn();
    decided(site);
    Future<void> uncover() =>
        show().whenComplete(() => _lift(why: 'the switch finished'));
    final zoom = card();
    if (zoom == null) return uncover();
    await zoom.cover(site,
        to: (show: uncover, shown: () => identical(shown(), site)));
  }

  /// Under the card, over everything else.
  Widget view() => ValueListenableBuilder(
        valueListenable: _covering,
        builder: (context, covering, _) => covering
            ? AbsorbPointer(
                child: ColoredBox(
                    color: Theme.of(context).scaffoldBackgroundColor),
              )
            : const IgnorePointer(child: SizedBox.expand()),
      );

  void dispose() {
    _disposed = true;
    _cap?.cancel();
    _covering.dispose();
  }
}

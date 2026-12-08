import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/channel_reply.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/utils/concurrency.dart';

/// Whether this platform has home screen widgets: Android's and iOS's.
bool get homeWidgetsHere => hostIsAndroid || hostIsIOS;

/// The home screen widgets' side of the app (HSW-001): it hands the native
/// widgets the snapshot [homeWidgetSnapshot] builds and the sites' icons,
/// which they draw from until the next one.
class HomeWidgets {
  HomeWidgets._();

  static final instance = HomeWidgets._();

  static const _channel =
      MethodChannel('org.codeberg.theoden8.webspace/home_widgets');

  /// Writes land in the order asked, so an older snapshot never overwrites a
  /// newer one.
  final SerialQueue _writes = SerialQueue('homeWidgetWrites');

  /// The icon bytes last sent per site: the icon stores hand back the same
  /// list while an icon is unchanged, so only a new one crosses again.
  Map<SiteId, Uint8List> _sentIcons = const {};

  /// Sends [snapshot] with [icons], the icon of each site that has one.
  void publish(
      {required Map<String, Object?> snapshot,
      required Map<SiteId, Uint8List> icons}) {
    if (!homeWidgetsHere) return;
    _writes.enqueue(() async {
      final changed = {
        for (final MapEntry(key: id, value: bytes) in icons.entries)
          if (!identical(_sentIcons[id], bytes)) id: bytes,
      };
      switch (await _channel.ask<Object?>('publish', arguments: {
        'snapshot': jsonEncode(snapshot),
        'icons': changed,
      })) {
        case Answered():
          _sentIcons = icons;
        case PlatformRefused(:final error):
          LogTag.shortcut.error('home widgets kept their last snapshot: $error');
        case NoPlugin():
          // A wake's engine draws no widgets.
          return;
      }
    });
  }
}

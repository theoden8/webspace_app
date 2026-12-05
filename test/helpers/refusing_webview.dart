import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_test/flutter_test.dart';

import 'fake_platform_controller.dart';

/// A native webview whose every call the platform refuses, as the plugin
/// reports a channel's error reply.
final class RefusingWebView extends Fake implements inapp.InAppWebViewController {
  /// The calls it was asked, in order.
  final List<Symbol> asked = [];

  @override
  final inapp.PlatformInAppWebViewController platform = FakePlatformController();

  @override
  dynamic getViewId() => null;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    asked.add(invocation.memberName);
    return Future<Never>.error(
        PlatformException(code: 'refused', message: 'the platform refused'));
  }
}

/// A headless webview whose dispose the platform refuses.
final class RefusingHeadless extends Fake implements inapp.HeadlessInAppWebView {
  @override
  Future<void> dispose() => Future<Never>.error(
      PlatformException(code: 'refused', message: 'the platform refused'));
}

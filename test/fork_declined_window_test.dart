// A window the app declines (onCreateWindow answering false: a blocked
// cross-domain hop, an intent it resolved, suppressed or must ask about) is
// dropped by the pinned fork on every platform, never loaded into the webview
// that asked for it (NESTED-011, EXT-009).
//
// Rung 5 (a test over source text): the decline is a closure in each
// platform's native code, which no Dart type describes. The fork holds the
// same rule in its own `verify/declined_window.test.mjs`; this reads the copy
// the app resolves, so a pin moved to a fork that loads a declined window
// again fails here. Whether the declined window's own load stops is a device's
// to show.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

typedef Decline = ({String package, String file, RegExp from, RegExp body});

final _declines = <String, Decline>{
  'android': (
    package: 'flutter_inappwebview_android',
    file: 'android/src/main/java/com/pichillilorenzo/flutter_inappwebview_android/webview/in_app_webview/InAppWebViewChromeClient.java',
    from: RegExp(r'public boolean onCreateWindow\('),
    body: RegExp(r'public void defaultBehaviour\([^)]*\)\s*\{'),
  ),
  'ios': (
    package: 'flutter_inappwebview_ios',
    file: 'ios/flutter_inappwebview_ios/Sources/flutter_inappwebview_ios/InAppWebView/InAppWebView.swift',
    from: RegExp(r'createWebViewWith configuration: WKWebViewConfiguration'),
    body: RegExp(r'callback\.defaultBehaviour = \{'),
  ),
  'macos': (
    package: 'flutter_inappwebview_macos',
    file: 'macos/flutter_inappwebview_macos/Sources/flutter_inappwebview_macos/InAppWebView/InAppWebView.swift',
    from: RegExp(r'createWebViewWith configuration: WKWebViewConfiguration'),
    body: RegExp(r'callback\.defaultBehaviour = \{'),
  ),
  'linux': (
    package: 'flutter_inappwebview_linux',
    file: 'linux/in_app_webview/in_app_webview.cc',
    from: RegExp(r'WebKitWebView\* InAppWebView::OnCreateWebView\('),
    body: RegExp(r'callback->defaultBehaviour = \[[^\]]*\]\([^)]*\)\s*\{'),
  ),
};

final _loads = RegExp(
  r'\bloadUrl\s*\(|\bloadRequest\s*\(|\bwebkit_web_view_load_\w+\s*\(|\.load\s*\(',
);

/// Each package's directory as `.dart_tool/package_config.json` resolves it.
Map<String, Directory> _packages() {
  final config = File('.dart_tool/package_config.json');
  final json = jsonDecode(config.readAsStringSync());
  final roots = <String, Directory>{};
  if (json case {'packages': final List<Object?> packages}) {
    for (final p in packages) {
      if (p case {'name': final String name, 'rootUri': final String root}) {
        roots[name] = Directory.fromUri(config.uri.resolve(root));
      }
    }
  }
  return roots;
}

/// [body] less its line comments, which name what upstream loaded.
String _code(String body) =>
    body.replaceAll(RegExp(r'(^|[ \t])//[^\n]*', multiLine: true), '');

String _bodyFrom(String src, {required int open}) {
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(open, i + 1);
  }
  throw StateError('unbalanced braces from $open');
}

String _declineBody(String src, {required Decline d}) {
  final start = src.indexOf(d.from);
  expect(start, greaterThanOrEqualTo(0), reason: 'no window callback in ${d.file}');
  final m = d.body.firstMatch(src.substring(start));
  expect(m, isNotNull, reason: 'no decline body in ${d.file}');
  return _code(_bodyFrom(src, open: start + m!.end - 1));
}

List<String> _loading(Map<String, String> sources) => [
  for (final MapEntry(key: platform, value: d) in _declines.entries)
    if (_loads.hasMatch(_declineBody(sources[platform]!, d: d))) platform,
];

Map<String, String> _pinned() {
  final roots = _packages();
  return {
    for (final MapEntry(key: platform, value: d) in _declines.entries)
      platform: File('${roots[d.package]!.path}/${d.file}').readAsStringSync(),
  };
}

/// Upstream's decline bodies, which loaded the window into the parent.
final _upstream = <String, (RegExp, String)>{
  'android': (
    RegExp(r'(public void defaultBehaviour\(@Nullable Boolean handledByClient\) \{\r?\n)'),
    '          view.loadUrl(url);\n',
  ),
  'ios': (
    RegExp(r'(callback\.defaultBehaviour = \{[^\n]*\n)'),
    '            self?.loadUrl(urlRequest: navigationAction.request, allowingReadAccessTo: nil)\n',
  ),
  'macos': (
    RegExp(r'(callback\.defaultBehaviour = \{[^\n]*\n)'),
    '            self?.loadUrl(urlRequest: navigationAction.request, allowingReadAccessTo: nil)\n',
  ),
  'linux': (
    RegExp(r'(callback->defaultBehaviour = \[[^\]]*\]\([^)]*\) \{\n)'),
    '    webkit_web_view_load_uri(parentWebview, captured_url.c_str());\n',
  ),
};

void main() {
  test('NESTED-011, EXT-009: no platform of the pinned fork loads a declined '
      'window into its parent', () {
    expect(_loading(_pinned()), isEmpty);
  });

  for (final MapEntry(key: platform, value: (pattern, line)) in _upstream.entries) {
    test('caught: $platform loading a declined window into its parent', () {
      final sources = _pinned();
      final src = sources[platform]!;
      final start = src.indexOf(_declines[platform]!.from);
      final planted = src.substring(0, start) +
          src.substring(start).replaceFirstMapped(pattern, (m) => '${m[1]}$line');
      expect(planted, isNot(src), reason: 'the planted load must be inserted');
      expect(_loading({...sources, platform: planted}), [platform]);
    });
  }
}

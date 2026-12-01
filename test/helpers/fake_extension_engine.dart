import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/container_names.dart';
import 'package:webspace/services/web_extension_attach_engine.dart';
import 'package:webspace/services/web_extension_native.dart';
import 'package:webspace/settings/web_extension.dart';

/// [ExtensionEngine] as WebKit answers it: a report by folder ([reports],
/// else [anyFolder]), a page shown only for an extension its home loads,
/// whose report has the page and which WebKit loads here, and each
/// extension's stored data by container, which [forget] deletes everywhere.
class FakeExtensionEngine implements ExtensionEngine {
  final Map<String, ExtensionReport> reports = {};

  /// What WebKit reports going wrong, as a test sends it.
  final StreamController<ExtensionProblem> problemsSent =
      StreamController.broadcast();
  ExtensionReport? anyFolder;
  /// Each page shown, with the route its container was set to first.
  final List<
    ({
      ExtensionPage page,
      WebExtensionId extension,
      ExtensionHome home,
      inapp.ProxySettings? proxy,
    })
  >
  shown = [];
  final Map<String, Set<WebExtensionId>> stored = {};

  /// Where [inspect] was asked, in order.
  final List<String> inspected = [];

  /// Whether a read never answers, as when WebKit ends the app reading.
  bool endsTheApp = false;

  @override
  Stream<ExtensionProblem> get problems => problemsSent.stream;

  @override
  Future<ExtensionReport?> inspect(String folder) async {
    inspected.add(folder);
    if (endsTheApp) await Completer<void>().future;
    return reports[folder] ?? anyFolder;
  }

  @override
  Future<bool> openPage(
    ExtensionPage page, {
    required WebExtensionId extension,
    required ExtensionHome home,
    required inapp.ProxySettings? proxy,
  }) async {
    final load = [
      for (final load in home.plan.loads)
        if (load.id == extension) load,
    ].firstOrNull;
    final report = load == null ? null : reports[load.folder] ?? anyFolder;
    if (report != null && !report.loadsHere) return false;
    final has = switch (page) {
      ExtensionPage.options => report?.hasOptionsPage ?? false,
      ExtensionPage.action => report?.hasAction ?? false,
    };
    if (!has) return false;
    shown.add((page: page, extension: extension, home: home, proxy: proxy));
    stored.putIfAbsent(home.container, () => {}).add(extension);
    return true;
  }

  @override
  Future<void> forget(WebExtensionId extension) async {
    for (final ids in stored.values) {
      ids.remove(extension);
    }
  }

  /// Who answers a tab request, as the app set it.
  Future<bool> Function(ExtensionTabRequest request)? tabHandler;

  @override
  void answerTabRequests(
    Future<bool> Function(ExtensionTabRequest request)? handler,
  ) {
    tabHandler = handler;
  }

  /// An extension asking for a tab at [url] from [container], as WebKit
  /// sends it; refused when the app set no one to answer.
  Future<bool> askForTab(
    WebExtensionId extension, {
    required ContainerName container,
    required Uri url,
  }) =>
      tabHandler?.call((extension: extension, container: container, url: url)) ??
      Future.value(false);
}

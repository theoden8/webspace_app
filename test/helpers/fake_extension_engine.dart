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
    _bind(home.container, proxy: proxy);
    shown.add((page: page, extension: extension, home: home, proxy: proxy));
    stored.putIfAbsent(home.container, () => {}).add(extension);
    running.add(home.container);
    return true;
  }

  /// The fork's route table, as `ProxyManager` keeps it: the rule each
  /// container was last given by a webview's build or a page's open, which
  /// one naming no proxy leaves as it stands; a container with none goes
  /// direct, the app writing no app-wide entry where each store binds its own.
  final Map<ContainerName, String> routes = {};

  /// Containers a webview of which, built with their extensions, is open:
  /// one of the extension controller's tabs, which the fork keeps it for
  /// when a delete stops a container's extensions.
  final Set<ContainerName> tabs = {};

  /// Containers whose extensions run.
  final Set<ContainerName> running = {};

  /// A mistake planted in [stop], as the fork or the app once had it.
  StopMistake? planted;

  void _bind(ContainerName container, {required inapp.ProxySettings? proxy}) {
    if (proxy?.proxyRules.firstOrNull?.url case final url?) {
      routes[container] = url;
    }
  }

  /// The site's webview on [container] built again with [settings], as the
  /// fork builds it: the store bound to their proxy before the first
  /// request, and the container's extensions run, the controller made where
  /// there is none, only where [settings] carry them.
  void built(
    ContainerName container, {
    required inapp.InAppWebViewSettings settings,
  }) {
    _bind(container, proxy: settings.proxySettings);
    if (settings.webExtensions == null) {
      tabs.remove(container);
      return;
    }
    tabs.add(container);
    running.add(container);
  }

  /// `ProxyController.clearProxyOverride(containerId:)`.
  void cleared(ContainerName container) => routes.remove(container);

  @override
  Future<void> forget(WebExtensionId extension) async {
    for (final ids in stored.values) {
      ids.remove(extension);
    }
  }

  /// The containers [stop] was asked of, in order.
  final List<ContainerName> stopped = [];

  @override
  Future<void> stop(ContainerName container) async {
    stopped.add(container);
    switch (planted) {
      case StopMistake.stopsNothing:
        return;
      case StopMistake.keepsOpen when tabs.contains(container):
        return;
      case StopMistake.keepsOpen || null:
        running.remove(container);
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

/// A mistake planted in [FakeExtensionEngine.stop].
enum StopMistake {
  /// It reaches nothing, as before a route change stopped any extension.
  stopsNothing,

  /// It keeps the extensions of a container a webview of which is open, as
  /// the fork's release did for a delete: a webview built again where the
  /// new route cannot be bound loads none, and the old controller runs them
  /// on the old route.
  keepsOpen,
}

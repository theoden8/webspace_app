import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/container_names.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/web_extension_attach_engine.dart';
import 'package:webspace/settings/web_extension.dart';

/// The fork's form of a site's extension plan: null for none. In developer
/// mode Web Inspector may inspect the extensions (WEBEXT-020).
inapp.WebExtensionAttach? nativeExtensions(ExtensionAttach attach) =>
    switch (attach) {
      NoExtensions() => null,
      AttachExtensions(:final persistent, :final loads) =>
        inapp.WebExtensionAttach(
          persistent: persistent,
          inspectable: DeveloperModeService.instance.enabled,
          contexts: [
            for (final load in loads)
              inapp.WebExtensionContextSpec(
                id: load.id,
                path: load.folder,
                revision: load.revision,
                grantedMatchPatterns: load.grants.matchPatterns.toList()
                  ..sort(),
                grantedPermissions: load.grants.permissions.toList()..sort(),
              ),
          ],
        ),
    };

/// A page of an extension a site opens over itself (WEBEXT-008).
enum ExtensionPage {
  /// Its options page.
  options,

  /// Its action: its popup, or its click event where it has no popup.
  action,
}

/// What WebKit reported reading an extension's files (WEBEXT-003): each
/// problem in WebKit's words, which pages it has to open, and whether
/// WebKit loads it on this device at all.
typedef ExtensionReport = ({
  List<String> problems,
  bool hasOptionsPage,
  bool hasAction,
  bool loadsHere,
});

/// What WebKit reported going wrong running an extension (WEBEXT-020): it
/// did not load, a page or popup of it could not be shown or failed to
/// load, or it asked for a tab or window that was refused. [message] is in
/// English, with WebKit's own words where it gave any.
typedef ExtensionProblem = ({WebExtensionId extension, String message});

/// What the app asks WebKit of an extension outside a webview's build.
/// Where the platform refuses, each answers as though nothing were there.
abstract interface class ExtensionEngine {
  /// What goes wrong running extensions, as WebKit reports it.
  Stream<ExtensionProblem> get problems;

  /// What WebKit reports reading the extension in [folder]; null where it
  /// reads none.
  Future<ExtensionReport?> inspect(String folder);

  /// Shows [page] of [extension] as [home]'s webviews run it, the
  /// container's route set to [proxy] first, as a webview built there sets
  /// it, so the extension starts on it (WEBEXT-021); false when it was not
  /// shown.
  Future<bool> openPage(
    ExtensionPage page, {
    required WebExtensionId extension,
    required ExtensionHome home,
    required inapp.ProxySettings? proxy,
  });

  /// Unloads [extension] wherever it runs and deletes what it stored in
  /// every site's container.
  Future<void> forget(WebExtensionId extension);

  /// Stops the extensions [container] runs, even where a webview of it is
  /// open, which runs none until it is built again; they start again with
  /// its next webview built with them, or its next page (WEBEXT-021).
  Future<void> stop(ContainerName container);

  /// Who answers an extension's request for a tab at a web page, true once
  /// it opened the page; with none, every such request is refused.
  void answerTabRequests(
    Future<bool> Function(ExtensionTabRequest request)? handler,
  );
}

final class NativeExtensionEngine implements ExtensionEngine {
  const NativeExtensionEngine();

  inapp.ContainerController get _native =>
      inapp.ContainerController.instance();

  @override
  Stream<ExtensionProblem> get problems => _native.webExtensionProblems.expand(
    (problem) => [
      if (WebExtensionId.parse(problem.extensionId) case final id?)
        (extension: id, message: problem.message),
    ],
  );

  /// [call] to the fork; null, logged as [failed], where the platform
  /// refused it or has no plugin for it.
  Future<T?> _plugin<T>(
    Future<T> Function() call, {
    required String failed,
  }) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      LogTag.webExtension.info('$failed: $e');
    } on MissingPluginException catch (e) {
      LogTag.webExtension.info('$failed: $e');
    }
    return null;
  }

  @override
  Future<ExtensionReport?> inspect(String folder) async {
    final report = await _plugin(
      () => _native.inspectWebExtension(folder),
      failed: 'inspect failed',
    );
    if (report == null) return null;
    return (
      problems: report.errors,
      hasOptionsPage: report.hasOptionsPage,
      hasAction: report.hasAction,
      loadsHere: report.loadsHere,
    );
  }

  @override
  Future<bool> openPage(
    ExtensionPage page, {
    required WebExtensionId extension,
    required ExtensionHome home,
    required inapp.ProxySettings? proxy,
  }) async {
    final attach = nativeExtensions(home.plan);
    if (attach == null) return false;
    return await _plugin(
          () => _native.openWebExtensionPage(
            containerId: home.container,
            attach: attach,
            extensionId: extension,
            page: switch (page) {
              ExtensionPage.options => inapp.WebExtensionPage.OPTIONS,
              ExtensionPage.action => inapp.WebExtensionPage.ACTION,
            },
            proxySettings: proxy,
          ),
          failed: '$extension page failed',
        ) ??
        false;
  }

  @override
  Future<void> forget(WebExtensionId extension) => _plugin(
        () async {
          final names = await _native.getAllContainerNames();
          await _native.removeWebExtensionData(
            extensionId: extension,
            containerIds: [
              for (final name in names) ?ContainerName.parse(name),
            ],
          );
        },
        failed: '$extension data stays',
      );

  @override
  Future<void> stop(ContainerName container) => _plugin(
        () => _native.releaseWebExtensions(containerId: container),
        failed: 'extensions of $container kept running',
      );

  @override
  void answerTabRequests(
    Future<bool> Function(ExtensionTabRequest request)? handler,
  ) {
    _native.setWebExtensionTabHandler(
      handler == null
          ? null
          : (request) async {
              final extension = WebExtensionId.parse(request.extensionId);
              final container = ContainerName.parse(request.containerId);
              final url = Uri.tryParse(request.url);
              if (extension == null || container == null || url == null) {
                return false;
              }
              return handler(
                (extension: extension, container: container, url: url),
              );
            },
    );
  }
}

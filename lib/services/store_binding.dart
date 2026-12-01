import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/container_names.dart';

/// The container and proxy a WebView is built with (`WebViewFactory.storeBinding`).
///
/// [releasesContainerProxy]: the container still carries a proxy this
/// process gave it and the site no longer names one, so it has to be
/// cleared (`ProxyManager.releaseContainerProxy`) before the first load.
typedef StoreBinding = ({
  ContainerName? containerId,
  inapp.ProxySettings? proxy,
  bool proxyUnavailable,
  bool proxyConfigured,
  bool relayDown,
  bool releasesContainerProxy,
});

extension StoreBindingRoute on StoreBinding {
  /// The site's route cannot be bound on this store yet: a proxy the site
  /// expects that the platform cannot take (SEC-009), or no relay running to
  /// carry it. Nothing that would run as the site starts here (a popup, a
  /// background check, an extension); the site's own webview is built
  /// blank.
  bool get routeUnbound => proxyUnavailable || relayDown;
}

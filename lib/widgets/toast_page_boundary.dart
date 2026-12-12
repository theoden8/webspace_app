import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Keeps a snackbar with the page that was visible when it was shown.
/// Call before rebuilding after the active site or tab changes.
class ToastPageBoundary {
  Object? _site;
  Object? _tab;
  Object? _scope;
  List<Object?> _tabs = const [];
  Object? _spared;

  /// The snackbar on screen announces a move to [site]: the next change of
  /// page keeps it if it lands there (WEBSPACE-021).
  void spare(Object site) => _spared = site;

  void follow({
    required Object? site,
    required Object? tab,
    required Object? scope,
    required Iterable<Object?> tabs,
    required ScaffoldMessengerState? messenger,
  }) {
    final nextTabs = tabs.toList();
    if (identical(site, _site) &&
        tab == _tab &&
        scope == _scope &&
        listEquals(nextTabs, _tabs)) {
      return;
    }
    _site = site;
    _tab = tab;
    _scope = scope;
    _tabs = nextTabs;
    final announced = identical(site, _spared);
    _spared = null;
    if (announced) return;
    // A queued snackbar must not appear on the next page after the current
    // one disappears.
    messenger?.clearSnackBars();
    messenger?.removeCurrentSnackBar();
  }
}

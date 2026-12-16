import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:webspace/platform/app_distribution.dart';
import 'package:webspace/platform/host_platform.dart' show IOException;
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/scriptlet_bundle_engine.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/utils/concurrency.dart';

/// A uBO release's scriptlets as the device converted them (CB-024).
typedef ScriptletRelease = ({
  String tag,
  DateTime installed,

  /// How many a rule can call: the scriptlets, not the functions they share.
  int count,

  /// What `ws_engine_use_scriptlets` reads.
  String engineJson,
});

/// What the settings row shows: the release in use, a newer one a check
/// found and left for the user to install, and when uBO was last asked.
typedef ScriptletState = ({
  ScriptletRelease? installed,
  String? offered,
  DateTime? checked,
});

/// What a download or a check came to.
sealed class ScriptletOutcome {
  const ScriptletOutcome();
}

/// [tag] is in use now.
final class ScriptletsInstalled extends ScriptletOutcome {
  const ScriptletsInstalled(this.tag, {required this.count});
  final String tag;
  final int count;
}

/// [tag], the latest release, was already in use.
final class ScriptletsCurrent extends ScriptletOutcome {
  const ScriptletsCurrent(this.tag);
  final String tag;
}

/// [tag] is out and waits for the user (CB-027).
final class ScriptletsOffered extends ScriptletOutcome {
  const ScriptletsOffered(this.tag);
  final String tag;
}

/// Nothing changed: uBO could not be reached, or what came back could not
/// be read. The release in use, if any, stays (CB-024).
final class ScriptletsNotChanged extends ScriptletOutcome {
  const ScriptletsNotChanged(this.why);
  final String why;
}

/// uBlock Origin's scriptlets, downloaded from its release only when the
/// user asks, or once a day when the user turned that on (CB-024, CB-027).
/// The code is uBO's, under GPL-3.0: it is fetched and converted on the
/// device and never ships with the app (LICENSE-002).
class ScriptletBundleService {
  ScriptletBundleService._();

  static final ScriptletBundleService instance = ScriptletBundleService._();

  static const String _file = 'release.json';

  /// A release's module graph is a few dozen files; past these it is not
  /// the shape this reads, and the download stops.
  static const int _maxModules = 96;
  static const int _maxModuleBytes = 1 << 20;

  /// Minimum spacing between automatic checks; a tap is never throttled.
  static const Duration autoCheckInterval = Duration(days: 1);

  FileStore? _storeOverride;
  FileStore get _store => _storeOverride ??=
      defaultFileStore('ubo_scriptlets', kind: StoreKind.data);

  final ValueNotifier<ScriptletState> _state =
      ValueNotifier((installed: null, offered: null, checked: null));

  /// The state, as the settings row and the content blocker follow it.
  ValueListenable<ScriptletState> get state => _state;

  final SingleFlight<(), ScriptletOutcome> _runs = SingleFlight();

  /// Reads the release in use from disk, with no network.
  Future<void> load() async {
    final String? text;
    try {
      text = await _store.readText(_file);
    } on IOException catch (e) {
      LogTag.contentBlocker.warning('Scriptlets unreadable: $e');
      return;
    }
    if (text == null) return;
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException catch (e) {
      LogTag.contentBlocker.warning('Scriptlets unreadable: $e');
      return;
    }
    _state.value = _stateFrom(json);
  }

  /// Downloads uBO's latest release and uses it: the user's tap, the one
  /// way a release first reaches the device.
  Future<ScriptletOutcome> download() =>
      _runs.run((), call: () => _install(force: true));

  /// The daily check, when the user turned it on and a release is in use.
  /// An App Store build offers what it finds and waits for a tap; any other
  /// installs it (CB-027). Never awaited on the startup path.
  Future<ScriptletOutcome?> maybeAutoUpdate({DateTime? now}) async {
    if (!AppPref.uboScriptletsAutoUpdate.value) return null;
    final s = _state.value;
    if (s.installed == null) return null;
    final checked = s.checked;
    if (checked != null &&
        (now ?? DateTime.now()).difference(checked) < autoCheckInterval) {
      return null;
    }
    return _runs.run((), call: () => _install(force: false));
  }

  /// Stops using the scriptlets and deletes them.
  Future<void> remove() async {
    try {
      await _store.delete(_file);
    } on IOException catch (e) {
      LogTag.contentBlocker.warning('Scriptlets not deleted: $e');
    }
    _state.value = (installed: null, offered: null, checked: null);
  }

  Future<ScriptletOutcome> _install({required bool force}) async {
    final latest = await _latestTag();
    if (latest == null) {
      return const ScriptletsNotChanged('no release named');
    }
    final current = _state.value;
    final now = DateTime.now();
    final installed = current.installed;
    if (installed != null) {
      switch (scriptletUpdateFor(
          installed: installed.tag,
          latest: latest,
          installsUnasked:
              force || hostDistribution == AppDistribution.direct)) {
        case ScriptletsUpToDate():
          await _save((installed: installed, offered: null, checked: now));
          return ScriptletsCurrent(latest);
        case OfferScriptlets(:final tag):
          await _save((installed: installed, offered: tag, checked: now));
          return ScriptletsOffered(tag);
        case InstallScriptlets():
          break;
      }
    }
    final modules = await _modulesOf(latest);
    if (modules == null) {
      return const ScriptletsNotChanged('a module did not download');
    }
    switch (convertUboScriptlets(modules)) {
      case ScriptletsUnreadable(:final why):
        LogTag.contentBlocker.warning('uBO $latest not read: $why');
        await _save((
          installed: installed,
          offered: current.offered,
          checked: now,
        ));
        return ScriptletsNotChanged(why);
      case ScriptletsRead(:final scriptlets):
        final release = (
          tag: latest,
          installed: now,
          count: scriptlets.where((s) => !s.name.endsWith('.fn')).length,
          engineJson: jsonEncode([for (final s in scriptlets) scriptletJson(s)]),
        );
        await _save((installed: release, offered: null, checked: now));
        LogTag.contentBlocker
            .info('uBO $latest scriptlets in use: ${release.count}');
        return ScriptletsInstalled(latest, count: release.count);
    }
  }

  Future<String?> _latestTag() async {
    switch (await fetchViaAppProxy(uboReleaseQuery,
        tag: LogTag.contentBlocker,
        maxBytes: 256 * 1024,
        headers: const {'Accept': 'application/vnd.github+json'})) {
      case FetchRefused() || FetchFailed():
        return null;
      case Fetched(:final response):
        try {
          return uboReleaseTag(jsonDecode(response.body));
        } on FormatException {
          return null;
        }
    }
  }

  /// The modules [tag]'s entry reaches, by path under `src/js/`; null when
  /// one does not download or the graph is not the shape this reads.
  Future<Map<String, String>?> _modulesOf(String tag) async {
    final modules = <String, String>{};
    final queue = Queue.of([scriptletEntryModule]);
    while (queue.isNotEmpty) {
      final path = queue.removeFirst();
      if (modules.containsKey(path)) continue;
      if (modules.length == _maxModules) return null;
      final source = switch (await fetchViaAppProxy(
          uboModuleUrl(tag, path: path),
          tag: LogTag.contentBlocker,
          maxBytes: _maxModuleBytes)) {
        Fetched(:final response) => response.body,
        FetchRefused() || FetchFailed() => null,
      };
      if (source == null) return null;
      modules[path] = source;
      final imports = scriptletImportsOf(source, path: path);
      if (imports == null) return null;
      queue.addAll(imports);
    }
    return modules;
  }

  Future<void> _save(ScriptletState next) async {
    _state.value = next;
    final installed = next.installed;
    try {
      await _store.ensure();
      await _store.writeText(_file,
          contents: jsonEncode({
            if (installed != null) ...{
              'tag': installed.tag,
              'installed': installed.installed.toIso8601String(),
              'count': installed.count,
              'scriptlets': jsonDecode(installed.engineJson),
            },
            'offered': ?next.offered,
            if (next.checked case final checked?)
              'checked': checked.toIso8601String(),
          }));
    } on IOException catch (e) {
      LogTag.contentBlocker.warning('Scriptlets not saved: $e');
    }
  }

  static ScriptletState _stateFrom(Object? json) {
    if (json is! Map<String, Object?>) {
      return (installed: null, offered: null, checked: null);
    }
    final installed = switch (json) {
      {
        'tag': final String tag,
        'installed': final String at,
        'count': final int count,
        'scriptlets': final List<Object?> scriptlets,
      } when DateTime.tryParse(at) != null =>
        (
          tag: tag,
          installed: DateTime.parse(at),
          count: count,
          engineJson: jsonEncode(scriptlets),
        ),
      _ => null,
    };
    return (
      installed: installed,
      offered: switch (json['offered']) {
        final String tag => tag,
        _ => null,
      },
      checked: switch (json['checked']) {
        final String at => DateTime.tryParse(at),
        _ => null,
      },
    );
  }

  /// Tests only: forgets the state and reads from [store].
  void debugReset({FileStore? store}) {
    _storeOverride = store;
    _state.value = (installed: null, offered: null, checked: null);
  }
}

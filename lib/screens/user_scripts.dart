import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/user_script_service.dart'
    show fetchUserScriptSource;
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/services/userscript_header.dart';
import 'package:webspace/services/outbound_http_types.dart' show OutboundProxy;
import 'package:webspace/settings/setting_labels.dart';
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/widgets/confirm_dialog.dart';
import 'package:webspace/widgets/dirty_guard.dart';
import 'package:webspace/widgets/setting_tile.dart';
import 'package:webspace/widgets/toast.dart';

/// Screen for managing user scripts.
///
/// Two usage modes:
///   1. **Per-site mode** ([enabledGlobalScriptIds] non-null) — edits per-site
///      scripts (via [onSave]) and per-site opt-in for global scripts (via
///      [onEnabledGlobalScriptIdsChanged]). Global script toggle controls
///      whether this site injects the global script, NOT the global master
///      switch. Edits to a global script's content propagate to all sites
///      via [onGlobalUserScriptsChanged].
///   2. **App Settings mode** ([enabledGlobalScriptIds] null) — manages the
///      global script library. The tiles shown come from [userScripts]
///      (treated as the master list). Toggling flips the script's master
///      [UserScriptConfig.enabled]; disabling stops the script on all sites.
///
/// Edits apply to the model immediately via callbacks. The parent Settings
/// screen handles webview reload when "Save Settings" is tapped.
class UserScriptsScreen extends StatefulWidget {
  final Localized title;
  final List<UserScriptConfig> userScripts;
  final void Function(List<UserScriptConfig>) onSave;

  /// Execute a script source on the current webview immediately.
  /// Returns console output captured during execution.
  final Future<String> Function(String source)? onRun;

  /// Callback to promote a script to global. When set, a long-press
  /// context menu offers "Make Global". The callback receives the script
  /// to add to global scripts; the caller is responsible for persisting it.
  final void Function(UserScriptConfig script)? onMakeGlobal;

  /// Global scripts displayed alongside site scripts (per-site mode) or as
  /// the primary list (App Settings mode passes them as [userScripts]).
  final List<UserScriptConfig> globalUserScripts;

  /// Callback when global scripts change (edit / add / delete).
  final void Function(List<UserScriptConfig>)? onGlobalUserScriptsChanged;

  /// Per-site opt-in set for global scripts. Non-null in per-site mode;
  /// the global tile switch toggles membership in this set. Null in
  /// App Settings (global library) mode.
  final Set<UserScriptId>? enabledGlobalScriptIds;

  /// Callback when the per-site opt-in set changes. Required in per-site
  /// mode.
  final void Function(Set<UserScriptId>)? onEnabledGlobalScriptIdsChanged;

  /// When true, the [userScripts] list IS the global library: tiles are
  /// rendered with the "Global" badge and have no enabled toggle (globals
  /// have no master switch — per-site opt-in is the only enable control).
  /// Add / edit / delete all operate on the global library.
  final bool isGlobalLibrary;

  /// Fired whenever the user scripts, globals, or per-site opt-in set
  /// changes. Parents use this to dispose the affected webview(s) so
  /// [initialUserScripts] (baked at creation time) are re-applied on the
  /// next render. Without this, list toggle / opt-in changes silently no-op
  /// until the webview is recreated for some other reason.
  final VoidCallback? onWebViewReset;

  /// Proxy of the site whose scripts are being edited, used when the editor
  /// downloads a script's URL source. Null (App Settings mode, or a caller
  /// with no site context) resolves to the app-global outbound proxy.
  final OutboundProxy proxy;

  const UserScriptsScreen({
    super.key,
    required this.title,
    required this.userScripts,
    required this.onSave,
    this.onRun,
    this.onMakeGlobal,
    this.globalUserScripts = const [],
    this.onGlobalUserScriptsChanged,
    this.enabledGlobalScriptIds,
    this.onEnabledGlobalScriptIdsChanged,
    this.isGlobalLibrary = false,
    this.onWebViewReset,
    required this.proxy,
  });

  @override
  State<UserScriptsScreen> createState() => _UserScriptsScreenState();
}

class _UserScriptsScreenState extends State<UserScriptsScreen> {
  late final List<UserScriptConfig> _scripts = _copy(widget.userScripts);
  late final List<UserScriptConfig> _globalScripts =
      _copy(widget.globalUserScripts);
  late final Set<UserScriptId> _enabledGlobalIds = {
    ...?widget.enabledGlobalScriptIds,
  };

  bool get _hasGlobal => _globalScripts.isNotEmpty;
  bool get _isPerSiteMode => widget.enabledGlobalScriptIds != null;

  /// Through the serializer, so a field added to the script cannot be left
  /// out of the copy.
  static List<UserScriptConfig> _copy(List<UserScriptConfig> scripts) => [
        for (final s in scripts) UserScriptConfig.fromJson(s.toJson()),
      ];

  void _syncSite() {
    widget.onSave(_scripts);
    widget.onWebViewReset?.call();
  }

  void _syncGlobal() {
    widget.onGlobalUserScriptsChanged?.call(_globalScripts);
    widget.onWebViewReset?.call();
  }

  void _syncEnabledGlobalIds() {
    widget.onEnabledGlobalScriptIdsChanged?.call(_enabledGlobalIds);
    widget.onWebViewReset?.call();
  }

  /// Opens [script] of [list] in the editor, or a new script when [script]
  /// is null, and stores what the editor saved where [script] is by then.
  Future<void> _edit(
    List<UserScriptConfig> list, {
    required UserScriptConfig? script,
    required VoidCallback sync,
  }) async {
    final result = await Navigator.push<UserScriptConfig>(
      context,
      MaterialPageRoute(
        builder: (_) => UserScriptEditScreen(
          script: script,
          onRun: widget.onRun,
          proxy: widget.proxy,
        ),
      ),
    );
    if (result == null) return;
    final at = script == null ? null : list.indexOf(script);
    if (at != null && at < 0) return;
    setState(() => at == null ? list.add(result) : list[at] = result);
    sync();
  }

  void _deleteScript(UserScriptConfig script) {
    setState(() => _scripts.remove(script));
    _syncSite();
  }

  void _deleteGlobalScript(UserScriptConfig script) {
    setState(() {
      _globalScripts.remove(script);
      _enabledGlobalIds.remove(script.id);
    });
    _syncGlobal();
    if (_isPerSiteMode) _syncEnabledGlobalIds();
  }

  Future<bool> _confirmDelete(
    UserScriptConfig script, {
    required bool isGlobal,
  }) async {
    final loc = AppLocalizations.of(context);
    return confirm(
      context,
      title: loc.userScriptsDeleteDialogTitle,
      body: isGlobal
          ? loc.userScriptsDeleteGlobalBody(script.name)
          : loc.userScriptsDeleteBody(script.name),
      confirmLabel: loc.commonDelete,
      destructive: true,
    );
  }

  /// Asks, then takes [script] out with [remove].
  Future<void> _deleteAsked(
    UserScriptConfig script, {
    required bool isGlobal,
    required ValueChanged<UserScriptConfig> remove,
  }) async {
    if (await _confirmDelete(script, isGlobal: isGlobal) && mounted) {
      remove(script);
    }
  }

  bool _canMakeGlobal({required bool isGlobal}) =>
      !isGlobal &&
      (widget.onMakeGlobal != null ||
          widget.onGlobalUserScriptsChanged != null);

  /// What a row's swipe and long-press sheet do, as a screen reader's
  /// custom actions.
  Map<CustomSemanticsAction, VoidCallback> _rowActions(
    UserScriptConfig script, {
    required bool isGlobal,
    required ValueChanged<UserScriptConfig> remove,
  }) {
    final loc = AppLocalizations.of(context);
    return {
      CustomSemanticsAction(label: loc.commonDelete): () => unawaited(
        _deleteAsked(script, isGlobal: isGlobal, remove: remove),
      ),
      if (_canMakeGlobal(isGlobal: isGlobal))
        CustomSemanticsAction(label: loc.userScriptsMakeGlobal): () =>
            unawaited(_makeGlobal(script)),
    };
  }

  /// The long-press sheet: delete, and for a site script, make it global.
  Future<void> _showActions(UserScriptConfig script,
      {required bool isGlobal}) async {
    final loc = AppLocalizations.of(context);
    final canMakeGlobal = _canMakeGlobal(isGlobal: isGlobal);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.delete, color: Theme.of(ctx).colorScheme.error),
              title: Text(loc.commonDelete),
              subtitle:
                  isGlobal ? Text(loc.userScriptsRemoveFromAllSites) : null,
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
            if (canMakeGlobal)
              ListTile(
                leading: const Icon(Icons.public),
                title: Text(loc.userScriptsMakeGlobal),
                subtitle: Text(loc.userScriptsMakeGlobalSubtitle),
                onTap: () => Navigator.pop(ctx, 'global'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'delete') {
      await _deleteAsked(script,
          isGlobal: isGlobal,
          remove: isGlobal ? _deleteGlobalScript : _deleteScript);
    } else if (action == 'global') {
      await _makeGlobal(script);
    }
  }

  Future<void> _makeGlobal(UserScriptConfig script) async {
    final loc = AppLocalizations.of(context);
    final confirmed = await confirm(
      context,
      title: loc.userScriptsMakeGlobal,
      body: loc.userScriptsMakeGlobalBody(script.name),
      confirmLabel: loc.userScriptsMakeGlobal,
      destructive: false,
    );
    if (!confirmed || !mounted || !_scripts.contains(script)) return;
    setState(() {
      _scripts.remove(script);
      _globalScripts.add(script);
      // Keep the script running on this site: opt in to its global id.
      if (_isPerSiteMode) _enabledGlobalIds.add(script.id);
    });
    _syncSite();
    _syncGlobal();
    if (_isPerSiteMode) _syncEnabledGlobalIds();
    ScaffoldMessenger.of(context).toast(loc.userScriptsMovedToGlobal(script.name));
  }

  /// [name] with the Global badge after it.
  Widget _globalTitle(AppLocalizations loc, {required String name}) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(child: Text(name)),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            loc.userScriptsGlobalBadge,
            style: TextStyle(fontSize: 10, color: scheme.onPrimaryContainer),
          ),
        ),
      ],
    );
  }

  static String _runsAt(AppLocalizations loc,
          {required UserScriptConfig script}) =>
      script.injectionTime == UserScriptInjectionTime.atDocumentStart
          ? loc.userScriptsRunsAtDocumentStart
          : loc.userScriptsRunsAtDocumentEnd;

  Widget _buildBody() {
    final loc = AppLocalizations.of(context);
    final allEmpty = _scripts.isEmpty && _globalScripts.isEmpty;
    if (allEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Text(
            loc.userScriptsEmpty,
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }

    return ListView(
      children: [
        for (var i = 0; i < _globalScripts.length; i++) _buildGlobalTile(i),
        if (_hasGlobal && _scripts.isNotEmpty) const Divider(height: 1),
        if (_scripts.isNotEmpty)
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _scripts.length,
            onReorder: (oldIndex, newIndex) {
              setState(() {
                if (newIndex > oldIndex) newIndex--;
                final item = _scripts.removeAt(oldIndex);
                _scripts.insert(newIndex, item);
              });
              _syncSite();
            },
            buildDefaultDragHandles: false,
            itemBuilder: (context, index) {
              final script = _scripts[index];
              // In global library mode the primary list IS the global
              // scripts: render with the "Global" badge, hide the per-item
              // enabled switch (globals have no master switch), and skip
              // the "Make Global" long-press action.
              final isGlobal = widget.isGlobalLibrary;
              return Dismissible(
                key: ValueKey('site_${script.name}_$index'),
                direction: DismissDirection.endToStart,
                background: Container(
                  color: Theme.of(context).colorScheme.error,
                  alignment: AlignmentDirectional.centerEnd,
                  padding: const EdgeInsetsDirectional.only(end: 16),
                  child: Icon(Icons.delete, color: Theme.of(context).colorScheme.onError),
                ),
                confirmDismiss: (_) =>
                    _confirmDelete(script, isGlobal: isGlobal),
                onDismissed: (_) => _deleteScript(script),
                child: Semantics(
                  customSemanticsActions: _rowActions(script,
                      isGlobal: isGlobal, remove: _deleteScript),
                  child: ListTile(
                    leading: ReorderableDragStartListener(
                      index: index,
                      child: const Icon(Icons.drag_handle),
                    ),
                    title: isGlobal
                        ? _globalTitle(loc, name: script.name)
                        : Text(script.name),
                    subtitle: Text(_runsAt(loc, script: script)),
                    trailing: isGlobal
                        ? null
                        : Switch(
                            value: script.enabled,
                            onChanged: (value) {
                              setState(() => script.enabled = value);
                              _syncSite();
                            },
                          ),
                    onTap: () => _edit(_scripts, script: script, sync: _syncSite),
                    onLongPress: isGlobal
                        ? null
                        : () => _showActions(script, isGlobal: false),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildGlobalTile(int index) {
    final loc = AppLocalizations.of(context);
    final script = _globalScripts[index];
    final editable = widget.onGlobalUserScriptsChanged != null;
    return Semantics(
      customSemanticsActions: editable
          ? _rowActions(script, isGlobal: true, remove: _deleteGlobalScript)
          : null,
      child: ListTile(
        leading: Icon(
          Icons.public,
          size: 20,
          color: Theme.of(context).colorScheme.primary,
        ),
        title: _globalTitle(loc, name: script.name),
        subtitle: Text(_runsAt(loc, script: script)),
        // Per-site opt-in is the only enable control for global scripts.
        // In per-site mode the switch toggles membership in this site's
        // [enabledGlobalScriptIds] set. No toggle otherwise.
        trailing: _isPerSiteMode
            ? Switch(
                value: _enabledGlobalIds.contains(script.id),
                onChanged: (value) {
                  setState(() => value
                      ? _enabledGlobalIds.add(script.id)
                      : _enabledGlobalIds.remove(script.id));
                  _syncEnabledGlobalIds();
                },
              )
            : null,
        onTap: editable
            ? () => _edit(_globalScripts, script: script, sync: _syncGlobal)
            : null,
        onLongPress:
            editable ? () => _showActions(script, isGlobal: true) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      floatingActionButton: FloatingActionButton(
        tooltip: AppLocalizations.of(context).userScriptsNewTitle,
        onPressed: () => _edit(_scripts, script: null, sync: _syncSite),
        child: const Icon(Icons.add),
      ),
      body: _buildBody(),
    );
  }
}

/// Screen for creating or editing a single user script.
class UserScriptEditScreen extends StatefulWidget {
  final UserScriptConfig? script;

  /// Execute a script and return console output captured during execution.
  final Future<String> Function(String source)? onRun;

  /// Proxy the URL-source download goes through. Null resolves to the
  /// app-global outbound proxy.
  final OutboundProxy proxy;

  const UserScriptEditScreen({
    super.key,
    this.script,
    this.onRun,
    required this.proxy,
  });

  @override
  State<UserScriptEditScreen> createState() => _UserScriptEditScreenState();
}

class _UserScriptEditScreenState extends State<UserScriptEditScreen>
    with DirtyGuard<UserScriptEditScreen> {
  late final _nameController =
      TextEditingController(text: widget.script?.name ?? '');
  late final _sourceController =
      TextEditingController(text: widget.script?.source ?? '');
  late final _urlController =
      TextEditingController(text: widget.script?.url ?? '');
  late var _injectionTime =
      widget.script?.injectionTime ?? UserScriptInjectionTime.atDocumentEnd;
  late var _bypassSitePolicy = widget.script?.bypassSitePolicy ?? false;
  late String? _urlSource = widget.script?.urlSource;
  bool _downloading = false;
  final _saveGuard = ReentryGuard();
  String? _runOutput;

  @override
  void initState() {
    super.initState();
    markClean();
    for (final c in [_nameController, _sourceController, _urlController]) {
      c.addListener(_changed);
    }
  }

  void _changed() {
    if (!mounted) return;
    _prefillName();
    setState(() {});
  }

  /// The header of the script as the editor holds it, read on each change
  /// as a build reads it (US-008).
  UserscriptHeader get _header => parseUserscriptHeader(UserScriptConfig(
        name: '',
        source: _sourceController.text,
        urlSource: _urlSource,
      ).fullSource);

  /// A new script with no name yet takes its header's `@name` (US-011); a
  /// name the user typed, or an existing script's, is never replaced.
  void _prefillName() {
    if (widget.script != null || _nameController.text.isNotEmpty) return;
    if (_header.name case final name?) _nameController.text = name;
  }

  @override
  Record snapshot() => (
        name: _nameController.text,
        source: _sourceController.text,
        url: _urlController.text,
        injectionTime: _injectionTime,
        bypassSitePolicy: _bypassSitePolicy,
      );

  @override
  void dispose() {
    _nameController.dispose();
    _sourceController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final loc = AppLocalizations.of(context);
    final url = _urlController.text.trim();
    if (_nameController.text.trim().isEmpty && url.isEmpty) {
      ScaffoldMessenger.of(context).toast(loc.userScriptsNameRequired);
      return;
    }
    if (url.isNotEmpty && (_urlSource == null || url != widget.script?.url)) {
      setState(() => _downloading = true);
      final result = await fetchUserScriptSource(url, proxy: widget.proxy);
      if (!mounted) return;
      if (result.source == null) {
        setState(() => _downloading = false);
        ScaffoldMessenger.of(context).toast(
          loc.userScriptsUrlDownloadFailed(result.error ?? ''),
        );
        return;
      }
      _urlSource = result.source;
    }
    if (url.isEmpty) _urlSource = null;
    _prefillName();
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _downloading = false);
      ScaffoldMessenger.of(context).toast(loc.userScriptsNameRequired);
      return;
    }
    Navigator.pop(
      context,
      UserScriptConfig(
        // Preserve the original id when editing so per-site opt-in sets
        // (enabledGlobalScriptIds) stay valid. A fresh script generates
        // a new id automatically.
        id: widget.script?.id,
        name: name,
        source: _sourceController.text,
        url: url.isEmpty ? null : url,
        urlSource: _urlSource,
        injectionTime: _injectionTime,
        // The list holds the enable switch; the editor keeps what it had.
        enabled: widget.script?.enabled ?? true,
        bypassSitePolicy: _bypassSitePolicy,
      ),
    );
  }

  Future<void> _runScript() async {
    final onRun = widget.onRun;
    if (onRun == null) return;
    final loc = AppLocalizations.of(context);
    final src = UserScriptConfig(
      name: '',
      source: _sourceController.text,
      urlSource: _urlSource,
    ).fullSource;
    if (src.isEmpty) return;
    setState(() => _runOutput = loc.userScriptsRunning);
    final output = await onRun(src);
    if (mounted) setState(() => _runOutput = output);
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final isEditing = widget.script != null;
    final header = _header;
    const urlHint = 'https://cdn.jsdelivr.net/npm/package/lib.min.js';
    return guardPop(
        child: Scaffold(
      appBar: AppBar(
        title: Text(
          isEditing ? loc.userScriptsEditTitle : loc.userScriptsNewTitle,
        ),
        actions: [
          if (widget.onRun != null)
            IconButton(
              icon: const Icon(Icons.play_arrow),
              onPressed: _runScript,
              tooltip: loc.userScriptsRunTooltip,
            ),
          IconButton(
            icon: const Icon(Icons.save),
            onPressed: () => _saveGuard.run(_save),
            tooltip: loc.commonSave,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameController,
            decoration: InputDecoration(
              labelText: loc.userScriptsNameLabel,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _urlController,
            decoration: InputDecoration(
              labelText: loc.userScriptsUrlLabel,
              hintText: urlHint,
              border: const OutlineInputBorder(),
              suffixIcon: _downloading
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
            ),
          ),
          if (_urlSource != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _urlController.text.trim() != widget.script?.url
                    ? loc.userScriptsCachedBytesWillRedownload(
                        _urlSource!.length,
                      )
                    : loc.userScriptsCachedBytes(_urlSource!.length),
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          const SizedBox(height: 16),
          // The header's @run-at decides the time when it names one
          // (US-010); the stored time stays for when it does not.
          DropdownButtonFormField<UserScriptInjectionTime>(
            key: ValueKey(header.runAt),
            initialValue: header.runAt ?? _injectionTime,
            decoration: InputDecoration(
              labelText: loc.userScriptsInjectionTimeLabel,
              border: const OutlineInputBorder(),
              helperText:
                  header.runAt == null ? null : loc.userScriptHeaderSetsRunAt,
            ),
            items: [
              for (final time in UserScriptInjectionTime.values)
                DropdownMenuItem(value: time, child: Text(time.label(loc))),
            ],
            onChanged: header.runAt != null
                ? null
                : (value) {
                    if (value != null) setState(() => _injectionTime = value);
                  },
          ),
          const SizedBox(height: 8),
          SettingTile(
            contentPadding: EdgeInsets.zero,
            title: loc.userScriptsBypassSitePolicyLabel,
            hint: loc.userScriptsBypassSitePolicyHint,
            control: Toggle(value: _bypassSitePolicy,
                onChanged: (v) => setState(() => _bypassSitePolicy = v)),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _sourceController,
            decoration: InputDecoration(
              labelText: _urlSource != null
                  ? loc.userScriptsSourceLabelAfterUrl
                  : loc.userScriptsSourceLabel,
              border: const OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
            maxLines: 15,
            minLines: 8,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
          if (!identical(header, noHeader)) _HeaderSummary(header: header),
          if (_runOutput != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                _runOutput!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    ));
  }
}

/// What the editor shows of a script's header: the pages it runs on and is
/// kept from, what WebSpace does not provide (US-012), and what is wrong
/// with it (US-008 to US-010).
class _HeaderSummary extends StatelessWidget {
  const _HeaderSummary({required this.header});

  final UserscriptHeader header;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    Localized listed(Iterable<String> values) => Localized.joined(
        [for (final v in values) Localized.verbatim(v)],
        by: Joined.list);
    final lines = <Localized>[
      switch (header.include) {
        EveryPage() => loc.userScriptHeaderEveryPage,
        NamedPages(patterns: []) => loc.userScriptHeaderNoPage,
        NamedPages(:final patterns) =>
          loc.userScriptHeaderRunsOn(listed(patterns.map((p) => p.written))),
      },
      if (header.exclude.isNotEmpty)
        loc.userScriptHeaderExcludes(
            listed(header.exclude.map((p) => p.written))),
      if (header.notProvided.isNotEmpty)
        loc.userScriptHeaderNotProvided(
            listed(header.notProvided.map(headerLine))),
      for (final problem in header.problems)
        switch (problem) {
          HeaderUnclosed() => loc.userScriptHeaderUnclosed,
          InvalidPattern(:final entry) => loc.userScriptHeaderInvalidPattern(
              Localized.verbatim(headerLine(entry))),
          UnknownRunAt(:final value) =>
            loc.userScriptHeaderUnknownRunAt(Localized.verbatim(value)),
        },
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(loc.userScriptHeaderTitle,
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final line in lines) Text(line),
        ],
      ),
    );
  }
}

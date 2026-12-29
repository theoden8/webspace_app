// Bridge configuration: the screen a user reaches when Tor cannot connect
// because the network is blocking it (TOR-016).
//
// Three ways in, deliberately, because the private one must not be the
// hardest: paste a line obtained elsewhere, fetch from the Tor Project over
// Moat, or pick snowflake and configure nothing. The Moat route is disclosed
// rather than silent — that request goes direct and tells the local network
// you are asking for bridges (LEAK-015).
//
// Editing does not restart Tor. Bridges are read only at bootstrap, so an
// edit while Tor is up is inert until a restart; the screen says so and
// offers the restart rather than performing one behind the user's back,
// which would drop every site's circuits because a text field changed.

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/services/tor_bridge_secure_storage.dart';
import 'package:webspace/services/tor_bridges.dart';
import 'package:webspace/services/tor_moat_client.dart';
import 'package:webspace/services/tor_service.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/hint_button.dart';
import 'package:webspace/widgets/setting_tile.dart';

/// Message for a rejected paste. Kept next to the parse result so the screen
/// never has to say a generic "invalid bridge" — a half-copied line has a
/// specific missing half, and that is what the user needs told.
String bridgeParseErrorMessage(AppLocalizations loc,
        {required TorBridgeParseError e}) =>
    switch (e) {
      TorBridgeParseError.empty => loc.torBridgeErrorEmpty,
      TorBridgeParseError.unknownTransport => loc.torBridgeErrorTransport(
          TorTransport.values.map((t) => t.wireName).join(' / ')),
      TorBridgeParseError.malformedAddress => loc.torBridgeErrorAddress,
      TorBridgeParseError.missingCertificate => loc.torBridgeErrorCert,
      TorBridgeParseError.missingDnsttArguments => loc.torBridgeErrorDnstt,
    };

String moatErrorMessage(AppLocalizations loc, {required MoatErrorKind kind}) =>
    switch (kind) {
      // Not "the service is down": on a censored network this is the
      // expected outcome, and the useful advice is the other route in.
      MoatErrorKind.unreachable => loc.torMoatErrorUnreachable,
      MoatErrorKind.malformed => loc.torMoatErrorMalformed,
      MoatErrorKind.noBridges => loc.torMoatErrorNoBridges,
      // A rejected captcha is handled by re-prompting, never surfaced here.
      MoatErrorKind.wrongSolution => loc.torMoatErrorMalformed,
    };

class TorBridgeSettingsScreen extends StatefulWidget {
  const TorBridgeSettingsScreen({
    super.key,
    this.storage,
    this.moatClientFactory,
  });

  /// Injected in tests. Production uses the real keystore.
  final TorBridgeSecureStorage? storage;

  /// Injected in tests so the Moat exchange can be driven without network.
  final MoatClient Function()? moatClientFactory;

  @override
  State<TorBridgeSettingsScreen> createState() =>
      _TorBridgeSettingsScreenState();
}

class _TorBridgeSettingsScreenState extends State<TorBridgeSettingsScreen> {
  late final TorBridgeSecureStorage _storage =
      widget.storage ?? TorBridgeSecureStorage();
  final _pasteController = TextEditingController();

  TorBridgeConfig _config = const TorBridgeConfig();
  bool _loading = true;
  late final _guard = ReentryGuard(onChange: () {
    if (mounted) setState(() {});
  });
  bool _restartNeeded = false;
  String? _pasteError;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _pasteController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await _storage.load();
    if (!mounted) return;
    setState(() {
      _config = loaded;
      _loading = false;
    });
  }

  /// Persist, then hand the configuration to the engine.
  ///
  /// Storage first: if the write fails there is nothing to tell tor about,
  /// and reporting success on a configuration that did not survive a restart
  /// would be a lie the user only discovers on the next launch.
  Future<void> _commit(TorBridgeConfig next) => _guard.run(() => _persist(next));

  Future<void> _persist(TorBridgeConfig next) async {
    final saved = await _storage.save(next);
    if (!mounted) return;
    if (!saved) return _settle();
    final needsRestart = TorService.instance.setBridges(next);
    setState(() {
      _config = next;
      _restartNeeded = _restartNeeded || needsRestart;
    });
  }

  /// Ends a step that did not change the configuration, saying [message].
  void _settle([String? message]) => setState(() => _message = message);

  Future<void> _addPasted() async {
    final loc = AppLocalizations.of(context);
    final TorBridgeLine line;
    switch (parseTorBridgeLine(_pasteController.text)) {
      case TorBridgeRefused(:final error):
        setState(() => _pasteError = bridgeParseErrorMessage(loc, e: error));
        return;
      case TorBridgeParsed(line: final parsed):
        line = parsed;
    }
    // Adding a line for a transport that is not selected would silently do
    // nothing at bootstrap, since torBridgeOptions only emits lines matching
    // the selected transport. Follow the line rather than drop it.
    final next = _config.copyWith(
      transport: line.transport,
      lines: [..._config.lines, line],
    );
    _pasteController.clear();
    setState(() => _pasteError = null);
    await _commit(next);
  }

  Future<void> _fetchFromMoat() async {
    final loc = AppLocalizations.of(context);
    final client = widget.moatClientFactory?.call() ?? MoatClient();
    await _guard.run(() => _fetch(client, loc: loc));
  }

  Future<void> _fetch(MoatClient client, {required AppLocalizations loc}) async {
    setState(() => _message = loc.torBridgesFetching);
    try {
      var attempt = await client.obtainBridges(_config.transport);

      if (attempt is MoatCaptchaRequired) {
        final solution = await _askCaptcha(attempt.challenge);
        if (solution == null) {
          // Cancelled: leave the configuration untouched rather than
          // committing a half-finished fetch.
          if (mounted) _settle();
          return;
        }
        attempt = MoatBridgesObtained(
          await client.submitSolution(attempt.challenge, solution: solution),
        );
      }

      final lines = (attempt as MoatBridgesObtained).lines;
      if (!mounted) return;
      setState(() => _message = null);
      await _persist(_config.copyWith(
        enabled: true,
        transport: lines.first.transport,
        lines: [..._config.lines, ...lines],
      ));
      if (mounted) {
        setState(() => _message = loc.torBridgesAdded(lines.length));
      }
    } on MoatException catch (e) {
      if (mounted) _settle(moatErrorMessage(loc, kind: e.kind));
    }
  }

  Future<String?> _askCaptcha(MoatChallenge challenge) => showDialog<String>(
        context: context,
        builder: (_) => _CaptchaDialog(challenge: challenge),
      );

  Future<void> _restartTor() => _guard.run(() async {
        await TorService.instance.restart();
        if (mounted) setState(() => _restartNeeded = false);
      });

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(loc.torBridgesTitle),
        actions: [
          HintButton(
            title: loc.torBridgesTitle,
            description: loc.torBridgesHint,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                SettingTile(
                  title: loc.torBridgesEnable,
                  hint: null,
                  lock: _guard.busy ? const Lock.because(null) : null,
                  control: Toggle(value: _config.enabled,
                      onChanged: (v) => _commit(_config.copyWith(enabled: v))),
                ),
                // Everything below the switch configures bridges, and with
                // the switch off none of it is in force. Showing it anyway
                // reads as a set of live settings that silently do nothing,
                // so the screen collapses to the one control that matters.
                if (_config.enabled) ...[
                  ChoiceTile<TorTransport>(
                    title: loc.torBridgesTransport,
                    hint: null,
                    values: TorTransport.values,
                    label: (t) => t.wireName,
                    value: _config.transport,
                    lock: _guard.busy ? const Lock.because(null) : null,
                    onChanged: (v) => _commit(_config.copyWith(transport: v)),
                  ),
                  if (_restartNeeded) _restartNotice(loc, theme: theme),
                  const Divider(),
                  _linesSection(loc, theme: theme),
                  // Only where BridgeDB actually hands bridges out.
                  // Snowflake and meek_lite answer the fetch with an HTTP
                  // 400, so offering the button there offers a request that
                  // cannot succeed — and neither needs it, since the app
                  // already carries their line.
                  if (_config.transport.moatDistributes) ...[
                    const Divider(),
                    _fetchSection(loc, theme: theme),
                  ],
                ]
                // Turning bridges off while tor is up still needs a restart
                // to take effect, so that notice outlives the section it
                // came from.
                else if (_restartNeeded)
                  _restartNotice(loc, theme: theme),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.all(Spacing.lg),
                    child: Text(_message!, style: theme.textTheme.bodySmall),
                  ),
              ],
            ),
    );
  }

  Widget _restartNotice(AppLocalizations loc, {required ThemeData theme}) =>
      Container(
        color: theme.colorScheme.secondaryContainer,
        padding: const EdgeInsets.symmetric(
            horizontal: Spacing.lg, vertical: Spacing.sm),
        child: Row(
          children: [
            Expanded(
              child: Text(loc.torBridgesRestartNeeded,
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSecondaryContainer)),
            ),
            TextButton(
              onPressed: _guard.busy ? null : _restartTor,
              child: Text(loc.torBridgesRestartNow),
            ),
          ],
        ),
      );

  Widget _linesSection(AppLocalizations loc, {required ThemeData theme}) {
    final lines = _config.lines
        .where((l) => l.transport == _config.transport)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              Spacing.lg, Spacing.md, Spacing.lg, Spacing.xs),
          child:
              Text(loc.torBridgesLinesHeading, style: theme.textTheme.labelLarge),
        ),
        if (lines.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
            child: Text(
              // Snowflake and meek are not allocated per user; the app
              // carries their published line, so an empty list is correct
              // there rather than a missing step.
              _config.transport.worksWithoutBridgeLine
                  ? loc.torBridgesBuiltInLine
                  : loc.torBridgesNoLines,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        for (final line in lines)
          ListTile(
            dense: true,
            // A bridge line runs past three lines of a phone width, and a
            // hard clip makes a correct line look corrupted. The user needs
            // to tell two stored bridges apart, not re-read the cert.
            title: Text(line.raw,
                style: theme.textTheme.bodySmall,
                maxLines: 3,
                overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: loc.torBridgesRemove,
              icon: const Icon(Icons.delete_outline),
              onPressed: _guard.busy
                  ? null
                  : () => _commit(_config.copyWith(
                      lines: _config.lines.where((l) => l != line).toList())),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(Spacing.lg),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _pasteController,
                  minLines: 1,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: loc.torBridgesPasteLabel,
                    errorText: _pasteError,
                    // Every paste error names which half of the line is
                    // wrong and what to do about it, and the default of one
                    // line cuts that off mid-sentence — the remedy is the
                    // half that gets lost.
                    errorMaxLines: 5,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) {
                    if (!_guard.busy) unawaited(_addPasted());
                  },
                ),
              ),
              const SizedBox(width: Spacing.sm),
              TextButton(
                onPressed: _guard.busy ? null : _addPasted,
                child: Text(loc.torBridgesAdd),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fetchSection(AppLocalizations loc, {required ThemeData theme}) =>
      Padding(
        padding: const EdgeInsets.all(Spacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // LEAK-015: the exposure is stated before the button, not after
            // it and not in a hint the user has to open.
            Text(
              loc.torBridgesFetchExposure,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: Spacing.sm),
            FilledButton.tonalIcon(
              onPressed: _guard.busy ? null : _fetchFromMoat,
              icon: const Icon(Icons.download_outlined),
              label: Text(loc.torBridgesFetch),
            ),
          ],
        ),
      );
}

/// The captcha the bridge service asks for. It owns its answer field, so the
/// field outlives the dialog's closing animation.
class _CaptchaDialog extends StatefulWidget {
  const _CaptchaDialog({required this.challenge});

  final MoatChallenge challenge;

  @override
  State<_CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<_CaptchaDialog> {
  final _answer = TextEditingController();

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: Text(loc.torBridgesCaptchaTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.memory(
              widget.challenge.imageBytes,
              semanticLabel: loc.torBridgesCaptchaImage,
            ),
            const SizedBox(height: Spacing.md),
            Text(loc.torBridgesCaptchaHelp, style: small),
            const SizedBox(height: Spacing.sm),
            // The service offers no audio or text challenge; a built-in
            // bridge or a pasted line needs none.
            Text(loc.torBridgesCaptchaAlternative, style: small),
            const SizedBox(height: Spacing.sm),
            TextField(
              controller: _answer,
              autofocus: true,
              decoration: InputDecoration(
                labelText: loc.torBridgesCaptchaAnswer,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(loc.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _answer.text),
          child: Text(loc.commonOk),
        ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/widgets/live_status.dart';

class FindToolbar extends StatefulWidget {
  final WebViewController? webViewController;
  final FindMatchesResult matches;
  final VoidCallback onClose;

  const FindToolbar({
    super.key,
    required this.webViewController,
    required this.matches,
    required this.onClose,
  });

  @override
  State<FindToolbar> createState() => _FindToolbarState();
}

class _FindToolbarState extends State<FindToolbar> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Shows [count] where the platform answers a find itself; where it
  /// reports through `onFindResult` (Android) the count is null.
  void _show(FindCount? count) {
    if (!mounted) return;
    setState(() {
      if (count == null) return;
      widget.matches.activeMatchOrdinal = count.active;
      widget.matches.numberOfMatches = count.total;
    });
  }

  Future<void> _next({required bool forward}) async {
    final controller = widget.webViewController;
    if (controller == null) return;
    _show(await controller.findNext(forward: forward));
  }

  void _close() {
    _searchController.clear();
    unawaited(widget.webViewController?.clearMatches());
    setState(() {
      widget.matches.numberOfMatches = 0;
      widget.matches.activeMatchOrdinal = 0;
    });
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final controller = widget.webViewController;
    final matchCounter =
        '${widget.matches.activeMatchOrdinal}/${widget.matches.numberOfMatches}';
    // Escape is the app's DismissIntent, which the search field hands up when
    // it has no toolbar of its own to hide.
    return Actions(
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) {
            _close();
            return null;
          },
        ),
      },
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 8.0),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchController,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: loc.findToolbarSearchHint,
                ),
                onChanged: (value) async {
                  if (controller == null) return;
                  if (value.isNotEmpty) {
                    _show(await controller.findAllAsync(find: value));
                  } else {
                    await controller.clearMatches();
                    _show((active: 0, total: 0));
                  }
                },
              ),
            ),
            LiveStatus(matchCounter),
            IconButton(
              tooltip: loc.findPreviousMatch,
              icon: Icon(Icons.navigate_before),
              onPressed: () => unawaited(_next(forward: false)),
            ),
            IconButton(
              tooltip: loc.findNextMatch,
              icon: Icon(Icons.navigate_next),
              onPressed: () => unawaited(_next(forward: true)),
            ),
            IconButton(
                tooltip: loc.commonClose,
                icon: Icon(Icons.close),
                onPressed: _close),
          ],
        ),
      ),
    );
  }
}

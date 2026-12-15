/// The app's own search a widget with no keyboard opens (HSW-003): a field
/// over the user's sites, as the Android widget's search screen lists them
/// ([findRows]), and what was typed searched or gone to. Its answer is the row
/// picked; the page decides what that does.
library;

import 'package:flutter/material.dart';

import 'package:webspace/controllers/link_controller.dart' show FindAsk;
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/add_site.dart' show UnifiedFaviconImage;
import 'package:webspace/services/home_widget_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';

class FindSheet extends StatefulWidget {
  const FindSheet(this.ask, {super.key});

  final FindAsk ask;

  @override
  State<FindSheet> createState() => _FindSheetState();
}

class _FindSheetState extends State<FindSheet> {
  final TextEditingController _typed = TextEditingController();

  late final Map<SiteId, WebViewModel> _models = {
    for (final m in widget.ask.models) m.siteId: m,
  };

  List<FindRow> get _rows =>
      findRows(_typed.text, sites: widget.ask.sites, search: widget.ask.search);

  @override
  void initState() {
    super.initState();
    _typed.addListener(_rebuild);
  }

  @override
  void dispose() {
    _typed.removeListener(_rebuild);
    _typed.dispose();
    super.dispose();
  }

  void _rebuild() => setState(() {});

  void _pick(FindRow row) => Navigator.of(context).pop(row);

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final searchName = switch (widget.ask.search) {
      final id? => _models[id]?.getDisplayName(),
      null => null,
    };
    final rows = _rows;
    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.lg,
        right: Spacing.lg,
        bottom: MediaQuery.of(context).viewInsets.bottom + Spacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _typed,
            autofocus: true,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) {
              if (rows.firstOrNull case final first?) _pick(first);
            },
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: searchName == null
                  ? loc.webSearchMenu
                  : loc.webSearchFieldHint(searchName),
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [for (final row in rows) _tile(loc, row: row)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(AppLocalizations loc, {required FindRow row}) => switch (row) {
        FindSite(:final id) => switch (_models[id]) {
            final site? => ListTile(
                leading: UnifiedFaviconImage.site(site, size: TapTargets.compact),
                title: Text(site.getDisplayName()),
                subtitle: Text(Uri.tryParse(site.initUrl)?.host ?? ''),
                onTap: () => _pick(row),
              ),
            null => const SizedBox.shrink(),
          },
        FindSearch(:final query, :final site) => ListTile(
            leading: const Icon(Icons.travel_explore),
            title: Text(query),
            subtitle: Text(loc.webSearchFieldHint(
                _models[site]?.getDisplayName() ?? site)),
            onTap: () => _pick(row),
          ),
        FindGo(:final query) => ListTile(
            leading: const Icon(Icons.arrow_outward),
            title: Text(query),
            onTap: () => _pick(row),
          ),
      };
}

/// The app's own search a widget with no keyboard opens (HSW-003): a screen
/// of its own, not a sheet over the site on screen, with a field over the
/// user's sites as the Android widget's search screen lists them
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

class FindPage extends StatefulWidget {
  const FindPage(this.ask, {super.key});

  final FindAsk ask;

  @override
  State<FindPage> createState() => _FindPageState();
}

class _FindPageState extends State<FindPage> {
  final TextEditingController _typed = TextEditingController();

  late final Map<SiteId, WebViewModel> _models = {
    for (final m in widget.ask.models) m.siteId: m,
  };

  late SiteId? _search = widget.ask.search;

  List<FindRow> get _rows =>
      findRows(_typed.text, sites: widget.ask.sites, search: _search);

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
    final searchName = switch (_search) {
      final id? => _models[id]?.getDisplayName(),
      null => null,
    };
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _typed,
          autofocus: true,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) {
            if (rows.firstOrNull case final first?) _pick(first);
          },
          decoration: InputDecoration(
            border: InputBorder.none,
            prefixIcon: const Icon(Icons.search),
            hintText: searchName == null
                ? loc.webSearchMenu
                : loc.webSearchFieldHint(searchName),
          ),
        ),
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          if (widget.ask.searches.length > 1) _searchChoice(),
          for (final row in rows) _tile(loc, row: row),
        ],
      ),
    );
  }

  /// The search site a typed query runs in, the default picked first.
  Widget _searchChoice() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
            horizontal: Spacing.lg, vertical: Spacing.sm),
        child: Row(
          children: [
            for (final id in widget.ask.searches)
              if (_models[id] case final site?)
                Padding(
                  padding: const EdgeInsets.only(right: Spacing.sm),
                  child: ChoiceChip(
                    avatar: UnifiedFaviconImage.site(site,
                        size: IconSizes.action),
                    label: Text(site.getDisplayName()),
                    selected: id == _search,
                    onSelected: (_) => setState(() => _search = id),
                  ),
                ),
          ],
        ),
      );

  Widget _tile(AppLocalizations loc, {required FindRow row}) => switch (row) {
        FindSite(:final id) => switch (_models[id]) {
            final site? => ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                leading: UnifiedFaviconImage.site(site, size: IconSizes.siteLeading),
                title: Text(site.getDisplayName()),
                subtitle: Text(Uri.tryParse(site.initUrl)?.host ?? ''),
                onTap: () => _pick(row),
              ),
            null => const SizedBox.shrink(),
          },
        FindSearch(:final query, :final site) => ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            leading: const Icon(Icons.travel_explore, size: IconSizes.siteLeading),
            title: Text(query),
            subtitle: Text(loc.webSearchFieldHint(
                _models[site]?.getDisplayName() ?? site)),
            onTap: () => _pick(row),
          ),
        FindGo(:final query) => ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            leading: const Icon(Icons.arrow_outward, size: IconSizes.siteLeading),
            title: Text(query),
            onTap: () => _pick(row),
          ),
      };
}

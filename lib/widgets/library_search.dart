import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';

/// What the search field over the webspaces finds, in either design: a
/// webspace by its name, a site by its name or its address.
extension type const LibraryQuery._(String _lower) {
  LibraryQuery(String typed) : this._(typed.trim().toLowerCase());

  bool get isEmpty => _lower.isEmpty;

  bool names(Webspace webspace) =>
      webspace.name.toLowerCase().contains(_lower);

  bool finds(WebViewModel site) =>
      site.getDisplayName().toLowerCase().contains(_lower) ||
      site.initUrl.toLowerCase().contains(_lower);
}

/// The search field over the webspaces, with a way to clear it.
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({
    super.key,
    required this.controller,
    required this.onChanged,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final loc = AppLocalizations.of(context);
    final none = OutlineInputBorder(
      borderRadius: BorderRadius.circular(Radii.xl),
      borderSide: BorderSide.none,
    );
    return TextField(
      key: const ValueKey('library-search'),
      controller: controller,
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        hintText: loc.librarySearchWebspaces,
        prefixIcon: const Icon(Icons.search),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: loc.commonClose,
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
                icon: const Icon(Icons.close),
              ),
        filled: true,
        fillColor: LibraryStyle.field(theme.brightness),
        border: none,
        enabledBorder: none,
        contentPadding: const EdgeInsets.all(Spacing.lg),
      ),
    );
  }
}

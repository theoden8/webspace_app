import 'package:flutter/material.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/widgets/accent_logo.dart';
import 'package:webspace/widgets/webspace_name.dart';

class WebspacesListScreen extends StatelessWidget {
  final List<Webspace> webspaces;
  final WebspaceId? selectedWebspaceId;
  final int totalSitesCount;
  final AccentColor accentColor;
  final Function(Webspace) onSelectWebspace;
  final Function() onAddWebspace;
  final Function(Webspace) onEditWebspace;
  final Function(Webspace) onDeleteWebspace;
  final Function(int oldIndex, {required int newIndex})? onReorder;

  const WebspacesListScreen({
    super.key,
    required this.webspaces,
    this.selectedWebspaceId,
    required this.totalSitesCount,
    required this.accentColor,
    required this.onSelectWebspace,
    required this.onAddWebspace,
    required this.onEditWebspace,
    required this.onDeleteWebspace,
    this.onReorder,
  });

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Center(
      child: Container(
        constraints: BoxConstraints(maxWidth: 600),
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                children: [
                  SizedBox(height: 32),
                  AccentLogo(
                    accentColor: accentColor,
                    size: 80,
                    brightness: Theme.of(context).brightness,
                  ),
                  SizedBox(height: 24),
                  Text(
                    loc.webspacesListSelectTitle,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  SizedBox(height: 8),
                  Text(
                    selectedWebspaceId != null
                        ? webspaces.firstWhere(
                            (ws) => ws.id == selectedWebspaceId,
                            orElse: () =>
                                Webspace(name: loc.webspacesListUnknownName),
                          ).name
                        : loc.webspacesListNoneSelected,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: 16),
                  if (webspaces.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32.0),
                      child: Text(
                        loc.webspacesListEmpty,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  SizedBox(height: 24),
                ],
              ),
            ),
            if (webspaces.isNotEmpty)
              SliverReorderableList(
                itemBuilder: (context, index) {
                  final webspace = webspaces[index];
                  final isSelected = selectedWebspaceId == webspace.id;
                  final isAll = webspace.id == WebspaceId.all;
                  final siteCount = isAll ? totalSitesCount : webspace.siteIndices.length;
                  // A hold lifts a card on a touch screen, a handle drags
                  // it with a mouse, as Flutter's own lists do (WEBSPACE-020).
                  final holdToMove = switch (Theme.of(context).platform) {
                    TargetPlatform.android ||
                    TargetPlatform.iOS ||
                    TargetPlatform.fuchsia => true,
                    TargetPlatform.linux ||
                    TargetPlatform.macOS ||
                    TargetPlatform.windows => false,
                  };
Widget action(IconData icon, {required String tooltip, required VoidCallback onPressed}) => IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: 40, minHeight: 40),
      onPressed: onPressed,
    );

                  final card = Semantics(
                    key: Key(webspace.id),
                    label: webspace.name,
                    button: true,
                    enabled: true,
                    child: Card(
                      margin: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      // The tint goes on the tile: a translucent card colour
                      // lets the card's own shadow show through it.
                      clipBehavior: Clip.antiAlias,
                      elevation: isSelected ? 4 : 1,
                      child: ListTile(
                        tileColor: isSelected
                            ? Theme.of(context)
                                .colorScheme
                                .secondary
                                .withValues(alpha: 0.15)
                            : null,
                        leading: Icon(
                          webspace.glyph?.icon ?? Icons.workspaces,
                          color: isSelected
                              ? Theme.of(context).colorScheme.secondary
                              : null,
                        ),
                        title: Text(
                          webspace.name,
                          style: TextStyle(
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                        subtitle: Text(loc.webspacesListSiteCount(siteCount)),
                        onTap: () => onSelectWebspace(webspace),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isAll) ...[
                              action(Icons.edit, tooltip: loc.commonEdit, onPressed: () => onEditWebspace(webspace)),
                              action(Icons.delete,
                                  tooltip: loc.commonDelete,
                                  onPressed: () => onDeleteWebspace(webspace)),
                              if (!holdToMove)
                              ReorderableDragStartListener(
                                index: index,
                                child: Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 12),
                                  child: Icon(
                                    Icons.drag_handle,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                            if (isSelected)
                              Padding(
                                padding: EdgeInsetsDirectional.only(start: 4, end: 8),
                                child: Icon(
                                  Icons.check_circle,
                                  color: Theme.of(context).colorScheme.secondary,
                                  size: 20,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                  return holdToMove && !isAll
                      ? ReorderableDelayedDragStartListener(
                          key: Key(webspace.id),
                          index: index,
                          child: card,
                        )
                      : card;
                },
                itemCount: webspaces.length,
                onReorder: (oldIndex, newIndex) {
                  // Don't allow moving "All" webspace (always at index 0)
                  if (oldIndex == 0 || newIndex == 0) return;
                  onReorder?.call(oldIndex, newIndex: newIndex);
                },
              ),
            SliverToBoxAdapter(
              child: Column(
                children: [
                  SizedBox(height: 16),
                  Semantics(
                    label: loc.webspacesListCreateButton,
                    button: true,
                    enabled: true,
                    child: ElevatedButton.icon(
                      onPressed: onAddWebspace,
                      icon: Icon(Icons.add),
                      label: Text(loc.webspacesListCreateButton),
                      style: ElevatedButton.styleFrom(
                        padding: EdgeInsets.symmetric(horizontal: 32, vertical: 16),
                      ),
                    ),
                  ),
                  SizedBox(height: 32),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

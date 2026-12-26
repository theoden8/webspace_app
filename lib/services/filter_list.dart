import 'package:webspace/settings/filter_list_id.dart';

class FilterList {
  final FilterListId id;
  String name;
  String url;
  bool enabled;
  DateTime? lastUpdated;
  int ruleCount;
  int skippedCount;

  /// Rules the user wrote in the app. Non-null marks a local list: it has no
  /// URL, is never downloaded, and its text is user intent rather than a
  /// cached blob, so it persists and exports with the list entry.
  String? rules;

  bool get isLocal => rules != null;

  FilterList({
    required this.id,
    required this.name,
    required this.url,
    this.enabled = false,
    this.lastUpdated,
    this.ruleCount = 0,
    this.skippedCount = 0,
    this.rules,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'enabled': enabled,
        'lastUpdated': lastUpdated?.toIso8601String(),
        'ruleCount': ruleCount,
        'skippedCount': skippedCount,
        if (rules != null) 'rules': rules,
      };

  /// Null for an entry without a string id, name and url; a wrong-typed
  /// optional field reads as absent.
  static FilterList? tryFromJson(Object? json) => switch (json) {
        {
          'id': final String raw,
          'name': final String name,
          'url': final String url,
        } when FilterListId.parse(raw) != null =>
          FilterList(
            id: FilterListId(raw),
            name: name,
            url: url,
            enabled: json['enabled'] == true,
            lastUpdated: switch (json['lastUpdated']) {
              final String at => DateTime.tryParse(at),
              _ => null,
            },
            ruleCount: switch (json['ruleCount']) {
              final int n => n,
              _ => 0,
            },
            skippedCount: switch (json['skippedCount']) {
              final int n => n,
              _ => 0,
            },
            rules: switch (json['rules']) {
              final String rules => rules,
              _ => null,
            },
          ),
        _ => null,
      };
}

/// A filter list the app offers on its own.
typedef _DefaultList = ({String id, String name, String url});

/// The lists the app offers, in the order Settings shows them. A list here
/// that an install was not offered yet is added to it once, not downloaded,
/// and stays gone once the user removes it (CB-002).
const List<_DefaultList> _defaultLists = [
  (
    id: 'easylist',
    name: 'EasyList',
    url: 'https://easylist.to/easylist/easylist.txt',
  ),
  (
    id: 'easyprivacy',
    name: 'EasyPrivacy',
    url: 'https://easylist.to/easylist/easyprivacy.txt',
  ),
  (
    id: 'fanboy-social',
    name: "Fanboy's Social",
    url: 'https://easylist.to/easylist/fanboy-social.txt',
  ),
  (
    id: 'fanboy-annoyance',
    name: "Fanboy's Annoyance",
    url: 'https://easylist.to/easylist/fanboy-annoyance.txt',
  ),
  (
    id: 'fanboy-cookiemonster',
    name: 'EasyList Cookie',
    url: 'https://secure.fanboy.co.nz/fanboy-cookiemonster.txt',
  ),
  (
    id: 'adguard-annoyances',
    name: 'AdGuard Annoyances',
    url: 'https://filters.adtidy.org/extension/ublock/filters/14.txt',
  ),
  // uBO's own lists: the only ones whose `+js(...)` rules may call the
  // scriptlets uBO marks trusted (CB-025), which the ads in a video need.
  (
    id: 'ubo-filters',
    name: 'uBlock filters',
    url: 'https://ublockorigin.github.io/uAssets/filters/filters.txt',
  ),
  (
    id: 'ubo-quick-fixes',
    name: 'uBlock filters - Quick fixes',
    url: 'https://ublockorigin.github.io/uAssets/filters/quick-fixes.txt',
  ),
];

/// How many of [_defaultLists] every install was offered before the app
/// recorded which it offered.
const int _offeredBeforeRecord = 4;

/// The default lists to add to an install that holds [held], given the ids
/// it [recorded] as offered (null before the app kept a record; an [upgrade]
/// from then was offered the first [_offeredBeforeRecord]), and the record
/// to keep after; null where nothing changes.
({List<FilterList> fresh, List<String> record})? offerNewDefaults({
  required List<String>? recorded,
  required bool upgrade,
  required List<FilterListId> held,
}) {
  final offered = {
    ...?recorded,
    if (recorded == null && upgrade)
      for (final d in _defaultLists.take(_offeredBeforeRecord)) d.id,
  };
  final fresh = [
    for (final d in _defaultLists)
      if (!offered.contains(d.id) && !held.contains(FilterListId(d.id)))
        FilterList(id: FilterListId(d.id), name: d.name, url: d.url),
  ];
  if (recorded != null && fresh.isEmpty) return null;
  return (
    fresh: fresh,
    record: {...offered, for (final d in _defaultLists) d.id}.toList(),
  );
}

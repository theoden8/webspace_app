import 'dart:typed_data';
import 'package:webspace/settings/site_ids.dart';

import 'package:webspace/controllers/let_go_table.dart';
import 'package:webspace/controllers/container_retire.dart';
import 'package:webspace/controllers/page_host.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/site_set_commit.dart';
import 'package:webspace/screens/add_site.dart' show FaviconUrlCache;
import 'package:webspace/services/archive.dart';
import 'package:webspace/services/archive_crypto.dart';
import 'package:webspace/services/archive_ids.dart';
import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/archive_membership_engine.dart';
import 'package:webspace/services/container_color_engine.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/container_native.dart';
import 'package:webspace/services/cookie_secure_storage.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/proxy_password_secure_storage.dart';
import 'package:webspace/services/step_flow.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/controllers/tab_vars.dart';
import 'package:webspace/services/tab_leaves.dart';
import 'package:webspace/services/webview_state_storage.dart';
import 'package:webspace/settings/site_field.dart';
import 'package:webspace/settings_import_engine.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/utils/concurrency.dart';
import 'package:meta/meta.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/services/cookie_manager.dart';

/// Why a passphrase is asked for; each reads differently.
enum PassphrasePurpose { moveSite, openArchive, restoreSections }

/// The questions the archive flows put to the user.
abstract interface class ArchivePrompts {
  Future<String?> passphrase(PassphrasePurpose purpose);

  /// Whether to create an archive while moving a site into it.
  Future<bool> createArchive();

  /// Whether an export bundles the [count] open archives.
  Future<bool> includeOpenArchives(int count);
}

/// What the archive flows ask of the page.
abstract interface class ArchiveHost implements PageHost {
  /// The cookies [model]'s webview holds now, or its model's when it has
  /// none, so they ride along across the archive boundary.
  Future<List<Cookie>> captureCookies(WebViewModel model);

  /// The next frame drawn, which builds the loaded sites' webviews and
  /// unmounts the rest.
  Future<void> endOfFrame();

  /// [change] in the parts the close's steps run it in, so the lists move
  /// in the drop's turn (`SiteSetCommit.stage`).
  SiteSetStage stageSites(SiteDrop drop);
}

/// Which rows of the lists belong to one open archive, so a close removes
/// exactly those.
class _ArchiveSlice {
  _ArchiveSlice({
    required this.siteIds,
    required this.webspaceIds,
    required this.webspaces,
    required this.containerKeys,
    required this.ids,
  });

  /// The ids its sites run under in the lists.
  final Set<SiteId> siteIds;
  final Set<WebspaceId> webspaceIds;
  final Set<Webspace> webspaces;

  /// Which of them its sealed state names otherwise (SEC-044).
  final ArchiveIds ids;

  /// Opaque container keys of the archive's sites, deleted on close so no
  /// archive-tier container directory outlives it (ARCH-007).
  final Set<ContainerKey> containerKeys;
}

/// Passphrase-gated archives on the page (spec `archive`): opening one puts
/// its sites in the lists marked archive-tier, closing seals them back.
class ArchiveController {
  ArchiveController(
    this._sites, {
    required ArchiveHost host,
    required ArchivePrompts prompts,
    required this.cookieStore,
    required this.proxyPasswords,
    required this.navStates,
    required Archive archive,
  })  : _host = host,
        _prompts = prompts,
        _archive = archive;

  final SiteRuntime _sites;
  final ArchiveHost _host;
  final ArchivePrompts _prompts;
  final CookieSecureStorage cookieStore;
  final ProxyPasswordSecureStorage proxyPasswords;
  final WebViewStateStorage navStates;

  /// Its slot pool initialises on first open or create, so a user who never
  /// touches the feature pays no secure-storage write at startup (ARCH-001).
  final Archive _archive;

  final Map<ArchiveHandle, _ArchiveSlice> _slices = {};

  /// Every change to which archives are open and to what they hold, one at
  /// a time: a close that ran between a move's steps sealed a state the move
  /// then changed, or left a site on the archive tier with no archive to
  /// hold it. Prompts run outside it.
  final SerialQueue _ops = SerialQueue('archiveOps');

  bool get anyOpen => _slices.isNotEmpty;

  List<ArchiveHandle> get openArchives => List.unmodifiable(_slices.keys);

  List<WebViewModel> sitesIn(ArchiveHandle handle) {
    final slice = _slices[handle];
    if (slice == null) return const [];
    return [
      for (final site in _sites.models)
        if (site.archiveContainerKey case final key?
            when slice.containerKeys.contains(key))
          site,
    ];
  }

  /// The open archive [m] belongs to, or null for an app-tier site. Read
  /// off its opaque container key, which only an archive-tier model has: an
  /// app-tier site a backup brought back under the same id is not the
  /// archive's (ARCH-007).
  ArchiveHandle? archiveOf(WebViewModel m) => switch (m.archiveContainerKey) {
    final key? => _slices.entries
        .where((e) => e.value.containerKeys.contains(key))
        .firstOrNull
        ?.key,
    null => null,
  };

  /// The handle for [passphrase] with its sites in the lists, or null when
  /// none matches. Done before returning: a caller writes into the handle
  /// and its slice right after.
  Future<ArchiveHandle?> open(String passphrase) =>
      _ops.run(() => _openHeld(passphrase));

  @Held(#_ops)
  Future<ArchiveHandle?> _openHeld(String passphrase) async {
    final handle = await _archive.tryOpen(passphrase);
    if (handle == null) return null;
    if (_slices.containsKey(handle)) return handle;
    await _settlePendingOut(handle);
    if (handle.state.pendingRemoval case final targetIds?) {
      if (targetIds.every((id) => _sites.webspaces.any(
          (w) => !w.isArchiveTier && w.id == id))) {
        await _archive.remove(handle);
        return null;
      }
      handle.state.pendingRemoval = null;
      await _archive.save(handle);
    }
    if (handle.state.sites.isEmpty && handle.state.webspaces.isEmpty) {
      await _archive.remove(handle);
      return null;
    }
    await _materialise(handle);
    return handle;
  }

  @Held(#_ops)
  Future<ArchiveHandle> _createHeld(String passphrase) async {
    final handle = await _archive.create(passphrase);
    await _materialise(handle);
    return handle;
  }

  /// [handle]'s sites and named collections at the end of the lists, marked
  /// archive-tier so neither enters app-tier persistence (ARCH-001).
  Future<void> _materialise(ArchiveHandle handle) async {
    final admitted = Admitted.of(
      handle.state.sites,
      listed: {for (final m in _sites.models) m.siteId},
      build: (record) => WebViewModel.fromJson(
        Map<String, dynamic>.from(record),
        stateSetterF: _host.rebuild,
        isArchiveTier: true,
      ),
    );
    final ids = admitted.ids;
    for (final model in admitted.sites) {
      final archived = ids.archived(model.siteId);
      model.archiveContainerKey =
          await _containerKeyFor(handle.key, siteId: archived);
      final cookieList = handle.state.cookies[archived];
      if (cookieList != null && cookieList.isNotEmpty) {
        model.setPendingArchiveCookies([
          for (final c in cookieList)
            cookieFromJson(Map<String, dynamic>.from(c)),
        ]);
      }
    }
    final webspaces = [
      for (final wsJson in handle.state.webspaces)
        Webspace.fromJson(Map<String, dynamic>.from(wsJson))
          ..isArchiveTier = true,
    ];
    for (final w in webspaces) {
      w.siteIds = [for (final id in w.siteIds) ids.listed(id)];
    }
    _slices[handle] = _ArchiveSlice(
      siteIds: {for (final m in admitted.sites) m.siteId},
      webspaceIds: {for (final w in webspaces) w.id},
      webspaces: webspaces.toSet(),
      containerKeys: {for (final m in admitted.sites) m.archiveContainerKey!},
      ids: ids,
    );
    await _host.commitSites(ArchiveOpened(
      sites: admitted,
      webspaces: webspaces,
      appTierMembership: {
        for (final MapEntry(key: ws, value: members)
            in handle.state.appTierMembership.entries)
          ws: [for (final id in members) ids.listed(id)],
      },
      rebuilt: (rebuilt) {
        final slice = _slices[handle]!;
        for (final (:was, :now) in rebuilt) {
          now
            ..archiveContainerKey = was.archiveContainerKey
            ..spoofTimezone = was.spoofTimezone;
          final cookieList = handle.state.cookies[ids.archived(now.siteId)];
          if (cookieList != null && cookieList.isNotEmpty) {
            now.setPendingArchiveCookies([
              for (final c in cookieList)
                cookieFromJson(Map<String, dynamic>.from(c)),
            ]);
          }
          slice.siteIds
            ..remove(was.siteId)
            ..add(now.siteId);
        }
      },
    ));
  }

  /// [m]'s record as its archive seals it, under the id [ids] names it by.
  static Map<String, dynamic> _sealedRecord(WebViewModel m,
          {required ArchiveIds ids}) =>
      {...m.toArchiveJson(), SiteField.siteId.key: ids.archived(m.siteId)};

  /// Which app-tier collections the listed sites [of] are in, under the ids
  /// [ids] seals them by, merged into [existing].
  Map<WebspaceId, List<SiteId>> _membership(
    ArchiveIds ids, {
    required Set<SiteId> of,
    Map<WebspaceId, List<SiteId>>? existing,
  }) {
    final out = <WebspaceId, List<SiteId>>{
      if (existing != null)
        for (final e in existing.entries) e.key: List<SiteId>.of(e.value),
    };
    for (final MapEntry(key: ws, value: members) in ArchiveMembershipEngine
        .record(_sites.webspaces, siteIds: of)
        .entries) {
      final bucket = out.putIfAbsent(ws, () => <SiteId>[]);
      for (final id in members.map(ids.archived)) {
        if (!bucket.contains(id)) bucket.add(id);
      }
    }
    return out;
  }

  /// ARCH-007: an HMAC of the archive key and the site id, shaped like an
  /// app-tier siteId (radix-36-dash-radix-36) so directory listings look
  /// uniform.
  static Future<ContainerKey> _containerKeyFor(
    Uint8List archiveKey, {
    required SiteId siteId,
  }) async {
    final mac = await ArchiveCrypto.hmac(archiveKey, info: 'container:$siteId');
    final bd = ByteData.view(mac.buffer, mac.offsetInBytes);
    final v1 =
        (bd.getUint16(0) * 0x100000000) + bd.getUint32(2); // 48-bit group
    final v2 = bd.getUint32(6);
    return ContainerKey.named(
        '${v1.toRadixString(36)}-${v2.toRadixString(36)}');
  }

  /// Seals [handle]: its sites, cookies and collections back into its state,
  /// saved; the key zeroed; its containers and every per-site trace outside
  /// the archive gone; its rows out of the lists. False when the sealed
  /// state does not fit its slot (ARCH-011): nothing changes and the
  /// archive stays open.
  Future<bool> close(ArchiveHandle handle) =>
      _ops.run(() => _closeHeld(handle));

  @Held(#_ops)
  Future<bool> _closeHeld(ArchiveHandle handle) async {
    await _settlePendingOut(handle);
    if (handle.state.pendingRemoval != null) {
      throw StateError('a site transfer is incomplete');
    }
    final slice = _slices[handle];
    if (slice == null) return true;
    final flow = CloseFlow._(this, handle: handle, slice: slice);
    final c = StepContext(flow);
    final table = closeTable;
    final next = table.runInput(c, from: ClosePlace.close);
    _closing = true;
    try {
      await table.run(c, from: next);
    } finally {
      _closing = false;
    }
    return flow.closed;
  }

  /// Whether a close is under way: the model's `"close" \in Kinds`.
  bool _closing = false;

  /// The table a close runs from, printed into the model (ARCH-007,
  /// ARCH-014).
  static StepTable<CloseFlow, ClosePlace> get closeTable => _closeTable;

  /// Closes every open archive; false when one stayed open because it did
  /// not fit its slot (ARCH-011).
  Future<bool> closeAll() => _ops.run(_closeAllHeld);

  /// Closes every open archive and, when all closed, runs [then] in the
  /// same turn, so no archive opens before [then] has replaced the rows the
  /// closed ones were materialised into (ARCH-010, SEC-044): an open waits
  /// for it and admits its sites against the rows [then] leaves. False,
  /// with [then] not run, when one stayed open (ARCH-011).
  Future<bool> closeAllThen(Future<void> Function(ArchivesClosed closed) then) =>
      _ops.run(() async {
        if (!await _closeAllHeld()) return false;
        await then(ArchivesClosed._(_ops));
        return true;
      });

  @Held(#_ops)
  Future<bool> _closeAllHeld() async {
    var all = true;
    for (final h in List<ArchiveHandle>.from(_slices.keys)) {
      if (!await _closeHeld(h)) all = false;
    }
    return all;
  }

  /// "Close this archive" on one of its sites.
  Future<void> closeArchiveOf(WebViewModel site) async {
    final handle = archiveOf(site);
    if (handle == null) return;
    if (await close(handle)) {
      _host.toast((loc) => loc.homeArchiveClosed);
    } else {
      _host.toast((loc) => loc.homeArchiveFull);
    }
  }

  /// Moves app-tier [model] into the archive a passphrase names, offering to
  /// create one when none matches. Always asks, so the menu entry says
  /// nothing about whether an archive exists. The row keeps its position;
  /// its tier flips and its webview rebuilds against the opaque container.
  Future<void> moveIn(WebViewModel model) async {
    if (model.isArchiveTier) return;
    // A file import's HTML lives only in app-tier HtmlImportStorage, which the
    // archive neither carries nor erases (ARCH-006). The menu hides this for
    // such a site; the guard is the gate no later entry point can skip.
    if (!model.archivable) return;
    final passphrase = await _prompts.passphrase(PassphrasePurpose.moveSite);
    if (passphrase == null || passphrase.isEmpty || !_host.mounted) return;

    // Found, the move runs in the turn that opened it; not found, the
    // create prompt runs outside the turns, and create and move share one.
    final ArchiveHandle? found;
    try {
      found = await _ops.run(() async {
        final target = await _openHeld(passphrase);
        if (target != null) await _moveInHeld(model, into: target);
        return target;
      });
    } on StateError catch (e) {
      _host.toast((loc) => loc.homeCouldNotOpenArchive(e.message));
      return;
    }
    if (found != null) return;
    if (!_host.mounted) return;
    if (!await _prompts.createArchive()) return;
    try {
      await _ops.run(() async {
        final target = await _createHeld(passphrase);
        try {
          await _moveInHeld(model, into: target);
        } finally {
          if (!model.isArchiveTier) await _removeEmptyHeld(target);
        }
      });
    } on StateError catch (e) {
      _host.toast((loc) => loc.homeCouldNotCreateArchive(e.message));
    }
  }

  @Held(#_ops)
  Future<void> _moveInHeld(WebViewModel model,
      {required ArchiveHandle into}) async {
    final target = into;
    // A turn since the prompt: the site may have moved or gone meanwhile.
    if (!_host.mounted || model.isArchiveTier || !_sites.models.holdsObject(model)) {
      return;
    }

    final capturedCookies = await _host.captureCookies(model);
    final ids = _slices[target]!.ids;
    final archived = ids.enter(model.siteId);
    // Before anything leaves the app tier (ARCH-011).
    final withSite = target.state.copyWith(
      sites: [...target.state.sites, _sealedRecord(model, ids: ids)],
      cookies: {
        ...target.state.cookies,
        archived: [for (final c in capturedCookies) c.toJson()],
      },
      appTierMembership: _membership(ids,
          of: {model.siteId}, existing: target.state.appTierMembership),
    );
    if (!Archive.fits(withSite)) {
      ids.forget(model.siteId);
      _host.toast((loc) => loc.homeArchiveFull);
      return;
    }
    // Derived before the flip so it is atomic: an archive-tier model with no
    // opaque id would rebuild against the cleartext `ws-<siteId>` container.
    final archiveContainerKey =
        await _containerKeyFor(target.key, siteId: archived);

    // The tier flips before the app-tier stores drop the site (ARCH-001): a
    // concurrent persist filters on `!isArchiveTier` when it rebuilds the
    // app-tier cookie and password maps, so one that read the site before
    // the flip and landed after the clears would re-persist it.
    LetGoTable.letGo(_sites, site: model);
    model.isArchiveTier = true;
    model.archiveContainerKey = archiveContainerKey;
    model.setPendingArchiveCookies(capturedCookies);
    await cookieStore.saveCookiesForSite(model.siteId, cookies: const []);
    await proxyPasswords.mutate((draft) {
      draft[ProxyPasswordKey.site(model.siteId)] = null;
    });
    if (_sites.isolation case Containers(:final engine)) {
      await engine.onSiteDeleted(ContainerKey.ofSite(model.siteId));
    }

    _slices[target]!.siteIds.add(model.siteId);
    _slices[target]!.containerKeys.add(archiveContainerKey);
    target.state.cookies[archived] =
        capturedCookies.map((c) => c.toJson()).toList();
    await _host.commitSites(SiteArchived(model, into: target));
    _host.toast((loc) => loc.homeSiteMovedToArchive,
        duration: const Duration(seconds: 6));
  }

  /// The archived copy of [site] in [into], written once its references
  /// settled so it names no app-tier site, and before the app tier drops it.
  Future<void> recordIn(WebViewModel site,
      {required ArchiveHandle into}) async {
    // Reached from _moveInHeld through SiteSetCommit's host, a hop no
    // static turn follows, so the turn is asserted here (rung 2).
    assert(_ops.isHeld, 'an archived copy written outside the move\'s turn');
    final ids = _slices[into]!.ids;
    into.state.sites.add(_sealedRecord(site, ids: ids));
    // Which app-tier collections the site came from: the runtime lists keep
    // it while the archive is open, and the persisted form strips it
    // (ARCH-001).
    into.state.appTierMembership
      ..clear()
      ..addAll(_membership(ids,
          of: {site.siteId}, existing: into.state.appTierMembership));
    await _archive.save(into);
    await FaviconUrlCache.invalidate(site.initUrl);
  }

  /// [moveIn] reversed, while the site's archive is open.
  Future<void> moveOut(WebViewModel model) => _ops.run(() async {
        if (!_host.mounted) return;
        await _moveOutHeld(model);
      });

  @Held(#_ops)
  Future<void> _moveOutHeld(WebViewModel model) async {
    if (!model.isArchiveTier) return;
    final handle = archiveOf(model);
    if (handle == null) return;
    await _settlePendingOut(handle);
    final slice = _slices[handle]!;

    final capturedCookies = await _host.captureCookies(model);
    final archived = slice.ids.archived(model.siteId);
    final recordIndex = handle.state.sites.indexWhere(
        (r) => SiteId.parse(r[SiteField.siteId.key]) == archived);
    if (recordIndex < 0) {
      throw StateError('archive site record is missing');
    }
    handle.state.pendingOut =
        ArchivePendingOut(index: recordIndex, siteId: model.siteId);
    var journaled = false;
    try {
      await _archive.save(handle);
      journaled = true;
    } finally {
      if (!journaled) handle.state.pendingOut = null;
    }
    final containerKey = model.archiveContainerKey;
    if ((containerKey, _sites.isolation)
        case (final key?, Containers(:final engine))) {
      await engine.containerNative.deleteContainer(key);
    }
    // The app-tier write lands while the archive still holds the original.
    LetGoTable.letGo(_sites, site: model);
    model.isArchiveTier = false;
    model.archiveContainerKey = null;
    model.cookies = capturedCookies;
    model.containerColor = ContainerColorEngine.release(
      [model.containerColor],
      paletteSize: kContainerPaletteSize,
      held: [
        for (final m in _sites.models)
          if (!m.isArchiveTier && !identical(m, model)) m.containerColor,
      ],
    ).single;
    await _host.commitSites(SiteUnarchived(model));
    // Out of the archive whether or not its record's removal saves: a save
    // that fails leaves the journal, which the next open, close or move
    // settles (_settlePendingOut).
    slice.siteIds.remove(model.siteId);
    if (containerKey != null) slice.containerKeys.remove(containerKey);
    slice.ids.forget(model.siteId);

    final oldSites = List<Map<String, dynamic>>.of(handle.state.sites);
    final oldCookies = Map<String, List<Map<String, dynamic>>>.of(
        handle.state.cookies);
    final oldMembership = <WebspaceId, List<SiteId>>{
      for (final e in handle.state.appTierMembership.entries)
        e.key: List<SiteId>.of(e.value),
    };
    handle.state.sites.removeAt(recordIndex);
    handle.state.cookies.remove(archived);
    ArchiveMembershipEngine.forget(handle.state.appTierMembership,
        siteId: archived);
    handle.state.pendingOut = null;
    var saved = false;
    try {
      await _archive.save(handle);
      saved = true;
    } finally {
      if (!saved) {
        handle.state.sites
          ..clear()
          ..addAll(oldSites);
        handle.state.cookies
          ..clear()
          ..addAll(oldCookies);
        handle.state.appTierMembership
          ..clear()
          ..addAll(oldMembership);
        handle.state.pendingOut =
            ArchivePendingOut(index: recordIndex, siteId: model.siteId);
      }
    }
    await _removeEmptyHeld(handle);
    _host.toast((loc) => loc.homeSiteMovedOutOfArchive);
  }

  /// A move out whose record's removal did not save (ARCH-011): the
  /// journal names the record, and the site is in the app tier once its
  /// commit landed, so the record goes; a save that fails again leaves
  /// both as they were, for the next try.
  @Held(#_ops)
  Future<void> _settlePendingOut(ArchiveHandle handle) async {
    final pending = handle.state.pendingOut;
    if (pending == null) return;
    final state = handle.state;
    final sites = List<Map<String, dynamic>>.of(state.sites);
    final cookies = Map<String, List<Map<String, dynamic>>>.of(state.cookies);
    final membership = <WebspaceId, List<SiteId>>{
      for (final e in state.appTierMembership.entries)
        e.key: List<SiteId>.of(e.value),
    };
    if (pending.index < state.sites.length &&
        _sites.models.any(
            (m) => !m.isArchiveTier && m.siteId == pending.siteId)) {
      final record = state.sites.removeAt(pending.index);
      final archived = SiteId.parse(record[SiteField.siteId.key]);
      if (archived != null) {
        state.cookies.remove(archived);
        ArchiveMembershipEngine.forget(state.appTierMembership,
            siteId: archived);
      }
    }
    state.pendingOut = null;
    var saved = false;
    try {
      await _archive.save(handle);
      saved = true;
    } finally {
      if (!saved) {
        state.sites
          ..clear()
          ..addAll(sites);
        state.cookies
          ..clear()
          ..addAll(cookies);
        state.appTierMembership
          ..clear()
          ..addAll(membership);
        state.pendingOut = pending;
      }
    }
  }

  @Held(#_ops)
  Future<void> _removeEmptyHeld(ArchiveHandle handle) async {
    final slice = _slices[handle];
    if (slice == null || slice.siteIds.isNotEmpty ||
        slice.webspaceIds.isNotEmpty || handle.state.pendingOut != null ||
        handle.state.pendingRemoval != null) return;
    await _archive.remove(handle);
    _slices.remove(handle);
  }

  Future<bool> removeKeepingSites(ArchiveHandle handle) => _ops.run(() async {
        final slice = _slices[handle];
        if (slice == null || !_host.mounted) return false;
        await _settlePendingOut(handle);
        if (handle.state.pendingRemoval != null) {
          throw StateError('a site transfer is incomplete');
        }
        for (final site in sitesIn(handle)) {
          await _moveOutHeld(site);
        }
        if (!_slices.containsKey(handle)) return true;
        final heldIds = {
          for (final w in _sites.webspaces)
            if (!w.isArchiveTier) w.id,
        };
        final targets = <Webspace, WebspaceId>{};
        for (final ws in _sites.webspaces) {
          if (!slice.webspaces.contains(ws)) continue;
          var id = ws.id;
          while (heldIds.contains(id)) id = WebspaceId.mint();
          heldIds.add(id);
          targets[ws] = id;
        }
        handle.state.pendingRemoval = targets.values.toList();
        var journaled = false;
        try {
          await _archive.save(handle);
          journaled = true;
        } finally {
          if (!journaled) handle.state.pendingRemoval = null;
        }
        for (final entry in targets.entries) {
          final ws = entry.key;
          ws.id = entry.value;
          ws.isArchiveTier = false;
        }
        await _host.commitSites(const ArchiveCollectionsKept());
        await _archive.remove(handle);
        _slices.remove(handle);
        return true;
      });

  /// Settings entry point: open the archive a passphrase names.
  Future<void> promptRestore() async {
    final passphrase =
        await _prompts.passphrase(PassphrasePurpose.openArchive);
    if (passphrase == null || passphrase.isEmpty || !_host.mounted) return;
    try {
      final handle = await open(passphrase);
      if (handle != null) {
        _host.toast((loc) => loc.homeArchiveOpened(
            handle.state.sites.length, handle.state.webspaces.length));
        return;
      }
      if (_host.mounted) {
        _host.toast((loc) => loc.homeNoMatchingArchiveTitle);
      }
    } on StateError catch (e) {
      _host.toast((loc) => loc.homeCouldNotOpen(e.message));
    }
  }

  /// The open archives as opaque encrypted sections for an export, when the
  /// user includes them; null otherwise. Asked only while one is open, so a
  /// backup with none open is byte-identical to one made without the
  /// feature.
  Future<List<String>?> sectionsForExport() async {
    if (_archive.openArchives.isEmpty) return null;
    if (!await _prompts.includeOpenArchives(_archive.openArchives.length)) {
      return null;
    }
    // Read in a turn: a close since the prompt leaves nothing to export.
    return _ops.run(() async => [
          for (final h in _archive.openArchives)
            await _archive.exportSection(h),
        ]);
  }

  /// An import's encrypted sections, restored one passphrase at a time until
  /// none is left or the user cancels.
  Future<void> restoreSections(List<String> sections) async {
    var remaining = List<String>.from(sections);
    while (remaining.isNotEmpty && _host.mounted) {
      final passphrase =
          await _prompts.passphrase(PassphrasePurpose.restoreSections);
      if (passphrase == null || passphrase.isEmpty) break;
      final before = remaining.length;
      final unmatched = await _ops.run(() =>
          _archive.importSections(passphrase,
              base64Sections: remaining, admit: sanitizeImportedArchive));
      if (!_host.mounted) return;
      final restored = before - unmatched.length;
      remaining = unmatched;
      _host.toast((loc) => restored > 0
          ? loc.homeRestoredArchivedSections(restored)
          : loc.homeNoSectionMatchedPassphrase);
    }
  }
}

/// The places a close waits at, as `activation.tla` names them: its input,
/// the sealed state's save, the sites leaving the lists, the frame that
/// takes their webviews, the containers' deletes, the traces' erasure.
enum ClosePlace { close, cSeal, cDrop, cFrame, cDelete, cErase, done }

/// One close as its table runs it: the archive, what of it is on the page,
/// and the state sealed from that.
final class CloseFlow {
  CloseFlow._(this.controller, {required this.handle, required this.slice});

  final ArchiveController controller;
  final ArchiveHandle handle;
  final _ArchiveSlice slice;

  SiteRuntime get _sites => controller._sites;

  /// The archive's sites on the page, by their opaque container keys: an
  /// app-tier site sharing an id is not sealed into the archive (ARCH-007).
  late final List<WebViewModel> owned = [
    for (final m in _sites.models)
      if (m.archiveContainerKey case final key?
          when slice.containerKeys.contains(key))
        m,
  ];

  /// Rows missing from the runtime mean something cleared the list under
  /// an open archive; sealing what is left would empty the archive. The
  /// state is kept as opened instead.
  late final bool intact = owned.length >= slice.siteIds.length;

  late final ArchiveState sealed = handle.state.copyWith(
    cookies: {
      for (final m in owned)
        slice.ids.archived(m.siteId): [for (final c in m.cookies) c.toJson()],
    },
    sites: [
      for (final m in owned) ArchiveController._sealedRecord(m, ids: slice.ids),
    ],
    // Renames, reorders and membership changes made while open persist.
    webspaces: [
      for (final w in _sites.webspaces)
        if (slice.webspaceIds.contains(w.id))
          Webspace(
            id: w.id,
            name: w.name,
            glyph: w.glyph,
            siteIds: [for (final id in w.siteIds) slice.ids.archived(id)],
          ).toJson(),
    ],
    appTierMembership: controller._membership(slice.ids, of: slice.siteIds),
  );

  /// The close ran to its end: false when the sealed state does not fit
  /// its slot (ARCH-011), which changes nothing.
  bool closed = false;

  /// The archive leaves the open ones and takes its sealed state; the app
  /// tier's lists stop naming its sites (ARCH-001).
  void seal() {
    controller._slices.remove(handle);
    if (intact) {
      handle.state.cookies
        ..clear()
        ..addAll(sealed.cookies);
      handle.state.sites
        ..clear()
        ..addAll(sealed.sites);
      handle.state.webspaces
        ..clear()
        ..addAll(sealed.webspaces);
      handle.state.appTierMembership
        ..clear()
        ..addAll(sealed.appTierMembership);
    } else {
      LogTag.archive.error(
        'close: ${slice.siteIds.length - owned.length} archived sites '
        'missing from the runtime; sealed state left as opened',
      );
    }
    ArchiveMembershipEngine.detach(_sites.webspaces, siteIds: slice.siteIds);
  }

  Future<void> save() async {
    if (intact) await controller._archive.save(handle);
    await controller._archive.close(handle);
  }

  /// The sites leave the lists, and so the loaded set and the screen, and
  /// let go of their webviews, which the next frame unmounts, in the page's
  /// own commit, which supersedes an activation in flight.
  late final SiteSetStage _drop = controller._host.stageSites(
    ArchiveClosed(sites: owned, webspaceIds: slice.webspaceIds),
  );

  /// What follows the commit, then the frame: a container a mounted
  /// webview still binds is not deleted (LIR-023), so the deletes wait for
  /// the frame that unmounts the sites' webviews.
  Future<void> frame() async {
    await _drop.follow();
    await controller._host.endOfFrame();
  }

  /// ARCH-007, best-effort: filesystems may retain freed blocks.
  Future<void> deleteContainers() async {
    if (_sites.isolation case Containers(:final engine)) {
      for (final key in slice.containerKeys) {
        await engine.containerNative.deleteContainer(key);
      }
    }
  }

  /// A `ws-<siteId>` for an archived site means some path bound one
  /// without the opaque id; it would otherwise name the site on disk until
  /// the next cold-start sweep. Then a defensive back-erasure of per-siteId
  /// app-tier state. Both skip an id an app-tier site also holds (a backup
  /// can bring one back), whose container and state are that site's own: the
  /// ARCH-006 overrides keep new writes out, and this catches entries
  /// written by builds that predate them and by any path that forgets the
  /// gate.
  Future<void> erase() async {
    // An id an app-tier site also holds names that site's own state: its
    // container, back stacks, cookies and proxy password stay.
    final appTier = {
      for (final m in _sites.models)
        if (!m.isArchiveTier) m.siteId,
    };
    final traces = {...slice.siteIds, ...slice.siteIds.map(slice.ids.archived)}
        .difference(appTier);
    if (_sites.isolation case Containers(:final engine)) {
      for (final sid in traces) {
        await engine.onSiteDeleted(ContainerKey.ofSite(sid));
      }
    }
    for (final sid in traces) {
      await controller.navStates.removeStatesForSite(sid);
      await controller.cookieStore.saveCookiesForSite(sid, cookies: const []);
    }
    for (final m in owned) {
      await FaviconUrlCache.invalidate(m.initUrl);
    }
    await controller.proxyPasswords.mutate((draft) {
      for (final sid in traces) {
        draft[ProxyPasswordKey.site(sid)] = null;
      }
    });
  }
}

final _closeKind = Field<FlowKind, CloseFlow>(FlowField.kind);

/// The archive's sites on the page, the model's `Archive`.
final _archiveSites = Constant<Iterable<SiteId>, CloseFlow>(
  ModelConst.archive,
  read: (w) => [for (final m in w.owned) m.siteId],
).value;

/// What the close asks of its archive before it starts: whether it is
/// still open, whether a close already runs, whether its sealed slice no
/// longer fits.
final _closeAsk = Port<CloseAsk, CloseFlow>(
  'ask',
  reads: {ModelVar.gone, ModelVar.fl},
  changes: const {},
  of: (w) => (
    open: () => w.controller._slices.containsKey(w.handle),
    running: () => w.controller._closing,
    tooBig: () => w.intact && !Archive.fits(w.sealed),
  ),
);

/// What the close's calls and marks do, each declared with what it changes
/// in the model: the commit's drop, the frame, the containers' delete; the
/// seal, its save and the erase change nothing the model holds.
final _closeDropPort = Port<SiteSetStage, CloseFlow>(
  'drop',
  reads: {ModelVar.page},
  changes: {
    ModelVar.gone,
    ModelVar.loaded,
    ModelVar.current,
    ModelVar.version,
    ModelVar.built,
    ModelVar.hist,
    ModelVar.warm,
    ModelVar.held,
    ModelVar.epoch,
    ModelVar.opener,
    ModelVar.link,
  },
  of: (w) => w._drop,
);
final _closeFramePort = Port<Future<void> Function(), CloseFlow>(
  'frame',
  reads: {ModelVar.current, ModelVar.version, ModelVar.page},
  changes: {ModelVar.views},
  of: (w) => w.frame,
);
final _closeDeletePort = Port<Future<void> Function(), CloseFlow>(
  'deleteContainers',
  reads: const {},
  changes: {ModelVar.boxes},
  of: (w) => w.deleteContainers,
);
final _closeSealPort = Port<CloseSeal, CloseFlow>(
  'seal',
  reads: const {},
  changes: const {},
  of: (w) => (
    seal: w.seal,
    save: w.save,
    erase: w.erase,
    closed: () => w.closed = true,
  ),
);

/// The archive's sites (`Archive`) and the sites on the list (`Listed`):
/// an archive is open while every one of its sites is listed.
final _closeArchive = Constant<Iterable<SiteId>, CloseFlow>(
  ModelConst.archive,
  read: (w) => w.slice.siteIds,
).value;
final _closeListedSites = Port<List<SiteId>, CloseFlow>(
  'listed',
  reads: const {},
  changes: const {},
  of: (w) => [for (final m in w._sites.models) m.siteId],
);
final _closeListed = Expr.base<Iterable<SiteId>, CloseFlow>(
  BaseOp.listed,
  args: const [],
  run: _closeListedSites.from,
);
final _closeOpenRule =
    _closeArchive.isNotEmpty & _closeArchive.less(_closeListed).isEmpty;
final _closeOpen = Expr.chosen<bool, CloseFlow>(
  among: _closeOpenRule,
  run: (c) {
    final open = _closeAsk.from(c).open();
    assert(
      open == _closeOpenRule.run(c),
      'an archive is open while its sites are listed',
    );
    return open;
  },
);
final _closeRunning = Expr.inFlight<CloseFlow>(
  FlowKind.close,
  run: (c) => _closeAsk.from(c).running(),
);
/// Whether the sealed slice no longer fits its slot: in the model, a world
/// whose archive has outgrown it (`ArchiveTooBig`).
final _closeTooBig = Expr.ofConstant<bool, CloseFlow>(
  ModelConst.archiveTooBig,
  run: (c) => _closeAsk.from(c).tooBig(),
);

final _closeLoaded = Mutable<Iterable<SiteId>, CloseFlow>.over(
  ModelVar.loaded,
  of: (w) => w._sites.vars.loaded,
);
final _closeCurrent = Mutable<SiteId?, CloseFlow>.over(
  ModelVar.current,
  of: (w) => w._sites.vars.current,
);
final _closeVersion = Mutable<int, CloseFlow>.over(
  ModelVar.version,
  of: (w) => w._sites.vars.version,
);
final _closeGone = Mutable<Iterable<SiteId>, CloseFlow>.remote(
  ModelVar.gone,
);
final _closeViews = Mutable<Iterable<SiteId>, CloseFlow>.remote(
  ModelVar.views,
);
final _closeBoxes = Mutable<Iterable<SiteId>, CloseFlow>.remote(
  ModelVar.boxes,
);
final _closeNoSite = Expr.constant<SiteId?, CloseFlow>(null, tla: '0');

final _closeDone = GoTo<CloseFlow, ClosePlace>(to(ClosePlace.done));

/// The traces outside the archive erased: the close has run.
final _closeErase = Await<CloseFlow, ClosePlace>(
  ActivationStep.closeEraseReply,
  at: ClosePlace.cErase,
  holds: null,
  call: Call.on(_closeSealPort, run: (c) => c.api.erase(), writes: const []),
  decide: Ends(
    StepOutcome.none,
    does: [Note((c) => _closeSealPort.from(c).closed())],
    next: _closeDone,
  ),
);

/// The containers no mounted webview binds are deleted.
final _closeDelete = retireContainers<SiteId, CloseFlow, ClosePlace>(
  ActivationStep.closeDeleteReply,
  at: ClosePlace.cDelete,
  port: _closeDeletePort,
  sites: _archiveSites,
  boxes: _closeBoxes,
  views: _closeViews,
  next: _closeErase,
);

/// The frame unmounts the webviews of sites no longer loaded.
final _closeFrame = Await<CloseFlow, ClosePlace>(
  ActivationStep.closeFrameReply,
  at: ClosePlace.cFrame,
  holds: null,
  call: Call.on(
    _closeFramePort,
    run: (c) => c.api(),
    writes: [_closeViews.becomes(_closeViews.value.less(_archiveSites))],
  ),
  decide: Ends(StepOutcome.none, next: _closeDelete),
);

/// The page's commit takes the archive's sites off the lists, the loaded
/// set and the screen, lets go of their webviews, and bumps the version.
final _closeDrop = Await<CloseFlow, ClosePlace>(
  ActivationStep.closeDropReply,
  at: ClosePlace.cDrop,
  holds: null,
  call: Call.on(
    _closeDropPort,
    run: (c) => c.api.prepare(),
    then: (c) => _closeDropPort.from(c).land(commit: c.commit),
    writes: [
      _closeGone.becomes(_closeGone.value.union(_archiveSites)),
      _closeLoaded.becomes(_closeLoaded.value.less(_archiveSites)),
      _closeCurrent.becomes(
        Expr.choose(
          when: _archiveSites.has(_closeCurrent.value),
          then: _closeNoSite,
          otherwise: _closeCurrent.value,
        ),
      ),
      _closeVersion.becomes(_closeVersion.value.plus(1)),
      ...webViewsGone(_archiveSites),
      ...TabVars.openersGone(_archiveSites),
    ],
  ),
  decide: Ends(StepOutcome.none, next: _closeFrame),
);

final _closeSeal = Await<CloseFlow, ClosePlace>(
  ActivationStep.closeSealReply,
  at: ClosePlace.cSeal,
  holds: null,
  call: Call.on(_closeSealPort, run: (c) => c.api.save(), writes: const []),
  decide: Ends(StepOutcome.none, next: _closeDrop),
);

/// The user closes an open archive (ARCH-007, ARCH-014): its sites leave
/// the lists before any container is touched, and its containers wait for
/// the frame that unmounts their webviews.
final _closeFlow = FlowInput<CloseFlow, ClosePlace>(
  ActivationStep.closeArchive,
  at: ClosePlace.close,
  enabled: _closeOpen & ~_closeRunning,
  decide: When(
    _closeTooBig,
    then: Ends(StepOutcome.skip, next: _closeDone),
    otherwise: Ends(
      StepOutcome.go,
      does: [
        _closeKind.becomes(Expr.constant(FlowKind.close)),
        Note((c) => _closeSealPort.from(c).seal()),
      ],
      next: _closeSeal,
    ),
  ),
);

final _closeSteps = _closeFlow.steps;

/// What a close asks before it starts ([_closeAsk]).
typedef CloseAsk = ({
  bool Function() open,
  bool Function() running,
  bool Function() tooBig,
});

/// The close's marks and the calls that change nothing the model holds
/// ([_closeSealPort]).
typedef CloseSeal = ({
  void Function() seal,
  Future<void> Function() save,
  Future<void> Function() erase,
  void Function() closed,
});

final StepTable<CloseFlow, ClosePlace> _closeTable = StepTable(
  ClosePlace.values,
  ending: {ClosePlace.done},
  vars: [_closeLoaded, _closeCurrent, _closeVersion],
  at: (place) => switch (place) {
    ClosePlace.close ||
    ClosePlace.cSeal ||
    ClosePlace.cDrop ||
    ClosePlace.cFrame ||
    ClosePlace.cDelete ||
    ClosePlace.cErase => _closeSteps[place]!,
    ClosePlace.done => const Leaves(),
  },
);

/// That every archive is closed and stays closed: made only inside the
/// archives' turn by [ArchiveController.closeAllThen], and true only while
/// that turn runs, so a replace of the rows that holds one lands where no
/// archive can open (ARCH-010, SEC-044).
final class ArchivesClosed {
  ArchivesClosed._(SerialQueue turn) : _turn = turn;

  /// A test's replace, with no archives around it.
  @visibleForTesting
  ArchivesClosed.inTest() : _turn = null;

  final SerialQueue? _turn;

  /// Whether the turn that closed them still runs.
  bool get held => _turn?.isHeld ?? true;
}

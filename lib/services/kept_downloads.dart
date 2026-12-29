import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:path_provider/path_provider.dart';

import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/download_engine.dart';
import 'package:webspace/services/download_manager.dart';
import 'package:webspace/services/file_dialog.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/view_key.dart';

/// Where a kept download is written while WebKit fetches it, and read back
/// once it has.
abstract interface class KeptFiles {
  /// A fresh absolute path for [filename] that no other download holds.
  Future<String> place(String filename);

  Future<Uint8List> read(String path);

  /// Removes the file at [path] and the folder [place] made for it.
  Future<void> discard(String path);
}

/// Saves a finished download where the user picks; null when they pick none.
typedef SaveDownload = Future<String?> Function(DownloadResult result);

/// The downloads WebKit keeps on iOS, macOS and Linux (DL-009).
///
/// The webview's own download carries the page's request: its cookies, its
/// proxy, a POST body, a link that answers once, a `blob:` or `data:` URL.
/// The app answers `onDownloadStarting` with a path for WebKit to write to,
/// follows the fork's events for that path into a [DownloadsService] task,
/// and offers the file to save once it is whole.
final class KeptDownloads {
  KeptDownloads({
    required this.events,
    required this.files,
    required this.save,
  });

  static final KeptDownloads instance = KeptDownloads(
    events: inapp.WebKitDownloads.instance.events,
    files: TempKeptFiles(),
    save: (result) => FileDialog.saveFile(
      dialogTitle: 'Save download',
      fileName: result.filename,
      bytes: result.bytes,
      mimeType: result.mimeType ?? 'application/octet-stream',
    ),
  );

  /// Whether this platform's webview keeps its downloads.
  static bool get offered => inapp.WebKitDownloads.isSupported;

  final Stream<inapp.WebKitDownloadEvent> events;
  final KeptFiles files;
  final SaveDownload save;
  final Map<String, ({DownloadTaskId task, String? mimeType})> _byPath = {};
  StreamSubscription<inapp.WebKitDownloadEvent>? _subscription;

  /// The answer to [request]: the path WebKit writes it to, its task listed.
  /// A download that cannot be placed is listed as failed and cancelled.
  Future<inapp.DownloadStartResponse> keep(
    inapp.DownloadStartRequest request, {
    ViewKey? view,
  }) async {
    _subscription ??= events.listen(_receive);
    final filename = DownloadPayload.deriveFilename(
      suggested: request.suggestedFilename,
      url: request.url.toString(),
      mimeType: request.mimeType,
    );
    final downloads = DownloadsService.instance;
    final task = downloads.start(
      filename: filename,
      url: request.url.toString(),
      bytesTotal: request.contentLength > 0 ? request.contentLength : null,
      view: view,
    );
    final String path;
    try {
      path = await files.place(filename);
    } on IOException catch (e, stack) {
      return _unplaced(task.id, error: e, stack: stack);
    } on MissingPlatformDirectoryException catch (e, stack) {
      return _unplaced(task.id, error: e, stack: stack);
    }
    _byPath[path] = (task: task.id, mimeType: request.mimeType);
    LogTag.download.debug('Kept download: url=${request.url}', sensitive: true);
    return inapp.DownloadStartResponse(handled: true, resultFilePath: path);
  }

  static inapp.DownloadStartResponse _unplaced(DownloadTaskId task,
      {required Exception error, required StackTrace stack}) {
    _failed(task, what: 'Download place', error: error, stack: stack);
    return inapp.DownloadStartResponse(
        handled: true, action: inapp.DownloadStartResponseAction.CANCEL);
  }

  Future<void> _receive(inapp.WebKitDownloadEvent event) async {
    final kept = _byPath[event.path];
    if (kept == null) return;
    final downloads = DownloadsService.instance;
    switch (event) {
      case inapp.WebKitDownloadProgress(:final bytesReceived, :final bytesTotal):
        downloads.updateProgress(kept.task,
            bytesDone: bytesReceived, bytesTotal: bytesTotal);
      case inapp.WebKitDownloadFailed(:final message, :final cancelled):
        _byPath.remove(event.path);
        if (cancelled) {
          downloads.cancel(kept.task);
        } else {
          downloads.fail(kept.task, message: message);
        }
        await _discard(event.path);
      case inapp.WebKitDownloadFinished():
        _byPath.remove(event.path);
        await _offer(event.path, task: kept.task, mimeType: kept.mimeType);
    }
  }

  Future<void> _offer(String path,
      {required DownloadTaskId task, required String? mimeType}) async {
    final downloads = DownloadsService.instance;
    try {
      final bytes = await files.read(path);
      downloads.updateProgress(task, bytesDone: bytes.length);
      final saved = await save(DownloadResult(
        bytes: bytes,
        filename: path.substring(path.lastIndexOf('/') + 1),
        mimeType: mimeType,
      ));
      if (saved == null) {
        downloads.cancel(task);
      } else {
        downloads.complete(task, savedPath: saved);
      }
    } on IOException catch (e, stack) {
      _failed(task, what: 'Download read', error: e, stack: stack);
    } on FileDialogFailure catch (e, stack) {
      _failed(task, what: 'Download save', error: e, stack: stack);
    } finally {
      await _discard(path);
    }
  }

  Future<void> _discard(String path) async {
    try {
      await files.discard(path);
    } on IOException catch (e) {
      LogTag.download.warning('Kept download not removed: $e', sensitive: true);
    }
  }

  static void _failed(DownloadTaskId task,
      {required String what,
      required Exception error,
      required StackTrace stack}) {
    LogTag.download.error('$what: $error\n$stack', sensitive: true);
    DownloadsService.instance.fail(task, message: error.toString());
  }
}

/// Kept downloads in the platform's temporary directory, each in a folder
/// of its own so two of one name never meet. What a killed process left
/// there is removed the first time one is placed. [place] fails with an
/// [IOException] or a [MissingPlatformDirectoryException].
final class TempKeptFiles implements KeptFiles {
  static const _folder = 'webspace-downloads';

  Future<String>? _root;
  int _next = 0;

  Future<String> _rootPath() => _root ??= () async {
        final root = '${(await getTemporaryDirectory()).path}/$_folder';
        await hostDeleteDirectory(root);
        await hostEnsureDirectory(root);
        return root;
      }();

  @override
  Future<String> place(String filename) async {
    final folder =
        '${await _rootPath()}/${DateTime.now().microsecondsSinceEpoch}-${_next++}';
    await hostEnsureDirectory(folder);
    return '$folder/$filename';
  }

  @override
  Future<Uint8List> read(String path) => hostReadFileBytes(path);

  @override
  Future<void> discard(String path) async {
    final slash = path.lastIndexOf('/');
    if (slash < 0) return;
    await hostDeleteDirectory(path.substring(0, slash));
  }
}

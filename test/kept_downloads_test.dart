import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/download_engine.dart';
import 'package:webspace/services/download_manager.dart';
import 'package:webspace/services/kept_downloads.dart';

import 'helpers/memory_kept_files.dart';

/// A download WebKit keeps (DL-009): the app answers with a path, follows the
/// fork's events for it into a task, and offers the whole file to save.
void main() {
  late StreamController<inapp.WebKitDownloadEvent> events;
  late MemoryKeptFiles files;
  late List<DownloadResult> offered;
  String? savedAt;

  KeptDownloads kept() => KeptDownloads(
        events: events.stream,
        files: files,
        save: (result) async {
          offered.add(result);
          return savedAt;
        },
      );

  inapp.DownloadStartRequest request({
    String url = 'https://app.example/report',
    String? suggestedFilename = 'report.pdf',
    int contentLength = 4,
  }) =>
      inapp.DownloadStartRequest(
        url: inapp.WebUri(url),
        suggestedFilename: suggestedFilename,
        mimeType: 'application/pdf',
        contentLength: contentLength,
      );

  Future<void> deliver(inapp.WebKitDownloadEvent event) async {
    events.add(event);
    await pumpEventQueue();
  }

  DownloadTask only() => DownloadsService.instance.tasks.single;

  setUp(() {
    DownloadsService.instance.resetForTest();
    events = StreamController<inapp.WebKitDownloadEvent>.broadcast();
    files = MemoryKeptFiles();
    offered = [];
    savedAt = '/home/user/Downloads/report.pdf';
  });

  tearDown(() => events.close());

  test('the answer names a path of its own for WebKit to write (DL-009)',
      () async {
    final downloads = kept();
    final first = await downloads.keep(request());
    final second = await downloads.keep(request());
    expect(first.resultFilePath, endsWith('/report.pdf'));
    expect(second.resultFilePath, isNot(first.resultFilePath));
    expect(first.action, isNull, reason: 'a CANCEL would drop the download');
    expect(DownloadsService.instance.tasks.map((t) => t.filename),
        ['report.pdf', 'report.pdf']);
    expect(DownloadsService.instance.tasks.first.bytesTotal, 4);
  });

  test('progress for the path moves its task (DL-009)', () async {
    final path = (await kept().keep(request())).resultFilePath!;
    await deliver(inapp.WebKitDownloadProgress(
        path: path, bytesReceived: 2, bytesTotal: 4));
    expect(only().bytesDone, 2);
    expect(only().state, DownloadState.downloading);
  });

  test('a finished download is offered whole, saved, and its file removed '
      '(DL-009)', () async {
    final path = (await kept().keep(request())).resultFilePath!;
    files.write(path, bytes: [1, 2, 3, 4]);
    await deliver(inapp.WebKitDownloadFinished(path: path));
    expect(offered.single.bytes, Uint8List.fromList([1, 2, 3, 4]));
    expect(offered.single.filename, 'report.pdf');
    expect(offered.single.mimeType, 'application/pdf');
    expect(only().state, DownloadState.completed);
    expect(only().savedPath, savedAt);
    expect(files.placed, isEmpty);
  });

  test('a save the user declines cancels the task and removes the file '
      '(DL-009)', () async {
    savedAt = null;
    final path = (await kept().keep(request())).resultFilePath!;
    files.write(path, bytes: [1]);
    await deliver(inapp.WebKitDownloadFinished(path: path));
    expect(only().state, DownloadState.cancelled);
    expect(files.placed, isEmpty);
  });

  test('a failure fails the task, a cancel cancels it, both remove the file '
      '(DL-009)', () async {
    final downloads = kept();
    final failing = (await downloads.keep(request())).resultFilePath!;
    final cancelling = (await downloads.keep(request())).resultFilePath!;
    await deliver(inapp.WebKitDownloadFailed(
        path: failing, message: 'connection lost', cancelled: false));
    await deliver(inapp.WebKitDownloadFailed(
        path: cancelling, message: 'cancelled', cancelled: true));
    final [cancelled, failed] = DownloadsService.instance.tasks; // newest first
    expect(failed.state, DownloadState.failed);
    expect(failed.errorMessage, 'connection lost');
    expect(cancelled.state, DownloadState.cancelled);
    expect(offered, isEmpty);
    expect(files.placed, isEmpty);
  });

  test('a file WebKit reported whole but that cannot be read fails the task',
      () async {
    final path = (await kept().keep(request())).resultFilePath!;
    await deliver(inapp.WebKitDownloadFinished(path: path));
    expect(only().state, DownloadState.failed);
    expect(offered, isEmpty);
  });

  test('a download that cannot be placed is cancelled and listed as failed',
      () async {
    final downloads = KeptDownloads(
      events: events.stream,
      files: _Unplaceable(),
      save: (_) async => null,
    );
    final answer = await downloads.keep(request());
    expect(answer.resultFilePath, isNull);
    expect(answer.action, inapp.DownloadStartResponseAction.CANCEL);
    expect(only().state, DownloadState.failed);
  });

  test('events for a path no download was given change nothing', () async {
    final path = (await kept().keep(request())).resultFilePath!;
    await deliver(const inapp.WebKitDownloadFinished(path: '/elsewhere/x'));
    await deliver(inapp.WebKitDownloadProgress(
        path: '$path.other', bytesReceived: 9, bytesTotal: null));
    expect(only().state, DownloadState.downloading);
    expect(only().bytesDone, 0);
  });
}

class _Unplaceable extends MemoryKeptFiles {
  @override
  Future<String> place(String filename) async =>
      throw const FileSystemException('read-only');
}

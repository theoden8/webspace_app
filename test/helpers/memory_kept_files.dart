import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:webspace/services/kept_downloads.dart';

/// [KeptFiles] in memory: each place is a fresh folder, as the temporary
/// directory's are, and WebKit's write is [write].
class MemoryKeptFiles implements KeptFiles {
  final Map<String, Uint8List> files = {};
  final Set<String> placed = {};
  int _next = 0;

  /// What WebKit writes to [path] as it downloads.
  void write(String path, {required List<int> bytes}) =>
      files[path] = Uint8List.fromList(bytes);

  @override
  Future<String> place(String filename) async {
    final path = '/kept/${_next++}/$filename';
    placed.add(path);
    return path;
  }

  @override
  Future<Uint8List> read(String path) async =>
      files[path] ?? (throw FileSystemException('no file', path));

  @override
  Future<void> discard(String path) async {
    files.remove(path);
    placed.remove(path);
  }
}

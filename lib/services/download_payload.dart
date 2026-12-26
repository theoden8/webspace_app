import 'dart:convert';
import 'dart:typed_data';

class DownloadResult {
  final Uint8List bytes;
  final String filename;
  final String? mimeType;

  DownloadResult({
    required this.bytes,
    required this.filename,
    this.mimeType,
  });
}

class DownloadException implements Exception {
  final String message;
  DownloadException(this.message);
  @override
  String toString() => 'DownloadException: $message';
}

/// What a download is made of before and after the wire: its name, a
/// `data:` URI or a page's base64 decoded, and the bound on its size.
abstract final class DownloadPayload {
  /// Hard ceiling on both the wire bytes buffered in memory and the
  /// decompressed body. The whole download is held in RAM before it is
  /// written to disk, so without a bound a hostile server can OOM the app
  /// two ways: an endless stream, or a tiny `Content-Encoding: gzip` body
  /// that inflates to gigabytes (a decompression bomb). This is a crash
  /// guard, not a product policy — it sits far above any realistic file.
  static const int defaultMaxBytes = 2 * 1024 * 1024 * 1024;

  /// RFC 6265 `Cookie:` header value from an ordered list of name/value
  /// pairs. Returns null if no pairs were supplied.
  static String? buildCookieHeader(
      Iterable<MapEntry<String, String>> cookies) {
    final parts = cookies
        .map((e) => '${e.key}=${e.value}')
        .toList(growable: false);
    return parts.isEmpty ? null : parts.join('; ');
  }

  /// Derives a filename from (in priority): [suggested] → last non-empty
  /// URL path segment → `download` + extension guessed from [mimeType].
  /// The result is sanitized so path separators and control chars never
  /// escape the downloads directory.
  static String deriveFilename({
    String? suggested,
    required String url,
    String? mimeType,
  }) {
    final s = (suggested ?? '').trim();
    if (s.isNotEmpty) return _sanitize(s);

    final segments = Uri.tryParse(url)?.pathSegments ?? const <String>[];
    for (final seg in segments.reversed) {
      if (seg.trim().isEmpty) continue;
      final String decoded;
      try {
        decoded = Uri.decodeComponent(seg);
      } on ArgumentError {
        // How the SDK reports a malformed %-escape.
        continue;
      }
      if (decoded.trim().isNotEmpty) return _sanitize(decoded);
    }

    final ext = _extensionForMime(mimeType);
    return 'download${ext ?? ''}';
  }

  static String _sanitize(String name) {
    return name
        .replaceAll(RegExp(r'[/\\]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1f]'), '')
        // Bidi controls reorder the rendered name without changing the bytes,
        // so a page can suggest "invoice\u202Egnp.exe" and have the save
        // dialog and file manager both show "invoiceexe.png".
        .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
        .trim();
  }

  /// Decodes a `data:` URI into bytes + filename + mime. Supports both
  /// base64 (`data:<mime>;base64,<payload>`) and URL-encoded
  /// (`data:<mime>,<payload>`) forms, with or without a mime.
  static DownloadResult decodeDataUri({
    required String url,
    String? suggestedFilename,
  }) {
    final uri = Uri.parse(url);
    if (uri.scheme != 'data') {
      throw DownloadException('Not a data URI: $url');
    }
    final data = UriData.fromUri(uri);
    final bytes = Uint8List.fromList(data.contentAsBytes());
    final mime = data.mimeType.isEmpty ? null : data.mimeType;
    // The data URI's "path" is the payload itself, which produces garbage
    // when fed to deriveFilename — pass an empty URL so it falls straight
    // through to the mime-based fallback.
    return DownloadResult(
      bytes: bytes,
      filename: deriveFilename(
        suggested: suggestedFilename,
        url: '',
        mimeType: mime,
      ),
      mimeType: mime,
    );
  }

  /// Wraps a base64 payload (e.g. from a blob:→FileReader round-trip) in a
  /// [DownloadResult]. The payload is the bare base64 string — no
  /// `data:<mime>;base64,` prefix.
  static DownloadResult fromBase64({
    required String base64Data,
    String? suggestedFilename,
    String? mimeType,
    String? sourceUrl,
    int maxBytes = defaultMaxBytes,
  }) {
    final trimmed = base64Data.trim();
    // The blob-download bridge handler is page-reachable, so a hostile page
    // could hand us an arbitrarily large base64 string. Unlike fetch(), this
    // decodes straight into RAM, so bound it. Estimate the decoded size from
    // the base64 length (4 chars -> 3 bytes) and reject before materializing.
    if (trimmed.length ~/ 4 * 3 > maxBytes) {
      throw DownloadException('Download exceeds size limit');
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(trimmed);
    } on FormatException catch (e) {
      throw DownloadException('Malformed base64: ${e.message}');
    }
    if (bytes.length > maxBytes) {
      throw DownloadException('Download exceeds size limit');
    }
    return DownloadResult(
      bytes: bytes,
      filename: deriveFilename(
        suggested: suggestedFilename,
        url: sourceUrl ?? '',
        mimeType: mimeType,
      ),
      mimeType: mimeType,
    );
  }

  static String? parseMime(String contentType) {
    final semi = contentType.indexOf(';');
    return (semi == -1 ? contentType : contentType.substring(0, semi)).trim();
  }

  static String? _extensionForMime(String? mime) {
    if (mime == null) return null;
    switch (mime) {
      case 'application/pdf':
        return '.pdf';
      case 'image/jpeg':
        return '.jpg';
      case 'image/png':
        return '.png';
      case 'image/gif':
        return '.gif';
      case 'image/webp':
        return '.webp';
      case 'image/svg+xml':
        return '.svg';
      case 'text/html':
        return '.html';
      case 'text/plain':
        return '.txt';
      case 'text/csv':
        return '.csv';
      case 'application/json':
        return '.json';
      case 'application/zip':
        return '.zip';
      case 'application/octet-stream':
        return null;
    }
    return null;
  }
}

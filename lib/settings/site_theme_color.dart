import 'dart:ui' show Color;

/// The colour a site's pages ask the browser's bars to take
/// (`<meta name="theme-color">`, PWA-002), always opaque, as browsers draw it.
/// Stored as `#rrggbb`.
extension type const SiteThemeColor._(int rgb) {
  /// The colour in [raw], as a page or a site's JSON gives it: `#rgb`,
  /// `#rgba`, `#rrggbb`, `#rrggbbaa`, or `rgb(...)`/`rgba(...)` with
  /// integer channels. Null for anything else. Alpha is dropped: a browser
  /// paints its bars opaque whatever the page asks.
  static SiteThemeColor? parse(String raw) {
    final s = raw.trim().toLowerCase();
    if (_hex.firstMatch(s) case final m?) {
      var digits = m[1]!;
      if (digits.length <= 4) {
        digits = [for (final c in digits.split('')) '$c$c'].join();
      }
      return SiteThemeColor._(int.parse(digits.substring(0, 6), radix: 16));
    }
    if (_rgb.firstMatch(s) case final m?) {
      final channels = [m[1]!, m[2]!, m[3]!].map(int.parse).toList();
      if (channels.any((c) => c > 255)) return null;
      return SiteThemeColor._(
          channels[0] << 16 | channels[1] << 8 | channels[2]);
    }
    return null;
  }

  static final _hex =
      RegExp(r'^#([0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$');
  static final _rgb = RegExp(
      r'^rgba?\(\s*(\d{1,3})\s*[,\s]\s*(\d{1,3})\s*[,\s]\s*(\d{1,3})\s*'
      r'(?:[,/]\s*[\d.]+%?\s*)?\)$');

  /// What a site's JSON stores.
  String get stored => '#${rgb.toRadixString(16).padLeft(6, '0')}';

  Color get color => Color(0xFF000000 | rgb);
}

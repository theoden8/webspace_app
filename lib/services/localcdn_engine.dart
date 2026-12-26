/// The single trusted CDN source for downloading resources.
/// All resources are fetched from cdnjs regardless of which CDN originally
/// hosted them. This means only cdnjs sees any request (once per resource).
const String _preferredCdnBase =
    'https://cdnjs.cloudflare.com/ajax/libs';

/// CDN URL patterns, each with groups 1, 2 and 3 for the library, the
/// version and the file, which the Android interceptor reads too.
final _cdnPatterns = [
  // cdnjs.cloudflare.com/ajax/libs/{lib}/{ver}/{file}
  RegExp(
      r'https?://cdnjs\.cloudflare\.com/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // cdn.jsdelivr.net/npm/{lib}@{ver}/{file}
  RegExp(
      r'https?://cdn\.jsdelivr\.net/npm/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
  // cdn.jsdelivr.net/gh/{user}/{lib}@{ver}/{file} (GitHub CDN)
  RegExp(
      r'https?://cdn\.jsdelivr\.net/gh/[^/]+/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
  // unpkg.com/{lib}@{ver}/{file}
  RegExp(
      r'https?://unpkg\.com/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
  // ajax.googleapis.com/ajax/libs/{lib}/{ver}/{file}
  RegExp(
      r'https?://ajax\.googleapis\.com/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // code.jquery.com/jquery-{ver}.min.js or jquery-{ver}.js
  RegExp(
      r'https?://code\.jquery\.com/(jquery)-([0-9.]+)(\.min\.js|\.js|\.slim\.min\.js|\.slim\.js)(?:\?.*)?$'),
  // code.jquery.com/ui/{ver}/jquery-ui.min.js
  RegExp(
      r'https?://code\.jquery\.com/(ui)/([0-9.]+)/(.+?)(?:\?.*)?$'),
  // stackpath.bootstrapcdn.com/bootstrap/{ver}/{file}
  RegExp(
      r'https?://stackpath\.bootstrapcdn\.com/(bootstrap)/([^/]+)/(.+?)(?:\?.*)?$'),
  // maxcdn.bootstrapcdn.com/bootstrap/{ver}/{file}
  RegExp(
      r'https?://maxcdn\.bootstrapcdn\.com/(bootstrap)/([^/]+)/(.+?)(?:\?.*)?$'),
  // cdn.bootcss.com/{lib}/{ver}/{file} (Chinese cdnjs mirror)
  RegExp(
      r'https?://cdn\.bootcss\.com/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // cdn.bootcdn.net/ajax/libs/{lib}/{ver}/{file}
  RegExp(
      r'https?://cdn\.bootcdn\.net/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // cdn.staticfile.org/{lib}/{ver}/{file} (Chinese CDN)
  RegExp(
      r'https?://cdn\.staticfile\.org/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // lib.sinaapp.com/js/{lib}/{ver}/{file} (Sina CDN)
  RegExp(
      r'https?://lib\.sinaapp\.com/js/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // libs.baidu.com/jquery/{ver}/{file}
  RegExp(
      r'https?://libs\.baidu\.com/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
  // pagecdn.io/lib/{lib}/{ver}/{file}
  RegExp(
      r'https?://pagecdn\.io/lib/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
];

/// Popular resources to pre-download. Each entry is (library, version, file)
/// as they appear on cdnjs.cloudflare.com.
/// These are the most commonly encountered CDN resources across the web.
const popularCdnResources = [
  ('jquery', '3.7.1', 'jquery.min.js'),
  ('jquery', '3.6.0', 'jquery.min.js'),
  ('jquery', '3.5.1', 'jquery.min.js'),
  ('jquery', '3.4.1', 'jquery.min.js'),
  ('jquery', '3.3.1', 'jquery.min.js'),
  ('jquery', '2.2.4', 'jquery.min.js'),
  ('jquery', '2.1.4', 'jquery.min.js'),
  ('jquery', '1.12.4', 'jquery.min.js'),

  ('twitter-bootstrap', '5.3.3', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '5.3.3', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '5.3.2', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '5.3.2', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '5.2.3', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '5.2.3', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '5.1.3', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '5.1.3', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '4.6.2', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '4.6.2', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '4.5.2', 'js/bootstrap.bundle.min.js'),
  ('twitter-bootstrap', '4.5.2', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '3.4.1', 'js/bootstrap.min.js'),
  ('twitter-bootstrap', '3.4.1', 'css/bootstrap.min.css'),
  ('twitter-bootstrap', '3.3.7', 'js/bootstrap.min.js'),
  ('twitter-bootstrap', '3.3.7', 'css/bootstrap.min.css'),

  // Popper.js (Bootstrap dependency)
  ('popper.js', '2.11.8', 'umd/popper.min.js'),
  ('popper.js', '2.11.6', 'umd/popper.min.js'),
  ('popper.js', '1.16.1', 'umd/popper.min.js'),

  ('font-awesome', '6.5.1', 'css/all.min.css'),
  ('font-awesome', '6.4.2', 'css/all.min.css'),
  ('font-awesome', '5.15.4', 'css/all.min.css'),
  ('font-awesome', '4.7.0', 'css/font-awesome.min.css'),

  ('lodash.js', '4.17.21', 'lodash.min.js'),

  ('moment.js', '2.29.4', 'moment.min.js'),
  ('moment.js', '2.30.1', 'moment.min.js'),

  ('axios', '1.6.7', 'axios.min.js'),
  ('axios', '1.6.2', 'axios.min.js'),
  ('axios', '0.21.4', 'axios.min.js'),

  ('animate.css', '4.1.1', 'animate.min.css'),

  ('modernizr', '2.8.3', 'modernizr.min.js'),

  ('underscore.js', '1.13.6', 'underscore-min.js'),

  ('backbone.js', '1.6.0', 'backbone-min.js'),

  ('d3', '7.9.0', 'd3.min.js'),
  ('d3', '7.8.5', 'd3.min.js'),

  ('Chart.js', '4.4.1', 'chart.umd.min.js'),
  ('Chart.js', '3.9.1', 'chart.min.js'),

  ('vue', '3.4.21', 'vue.global.prod.min.js'),
  ('vue', '2.7.16', 'vue.min.js'),
  ('vue', '2.6.14', 'vue.min.js'),

  ('react', '18.2.0', 'umd/react.production.min.js'),
  ('react-dom', '18.2.0', 'umd/react-dom.production.min.js'),

  ('angular.js', '1.8.3', 'angular.min.js'),

  ('leaflet', '1.9.4', 'leaflet.min.js'),
  ('leaflet', '1.9.4', 'leaflet.min.css'),

  ('highlight.js', '11.9.0', 'highlight.min.js'),
  ('highlight.js', '11.9.0', 'styles/default.min.css'),

  ('Swiper', '11.0.5', 'swiper-bundle.min.js'),
  ('Swiper', '11.0.5', 'swiper-bundle.min.css'),

  ('normalize', '8.0.1', 'normalize.min.css'),

  ('limonte-sweetalert2', '11.10.5', 'sweetalert2.all.min.js'),

  ('select2', '4.0.13', 'js/select2.min.js'),
  ('select2', '4.0.13', 'css/select2.min.css'),

  ('jqueryui', '1.13.2', 'jquery-ui.min.js'),
  ('jqueryui', '1.13.2', 'themes/base/jquery-ui.min.css'),

  ('slick-carousel', '1.8.1', 'slick.min.js'),
  ('slick-carousel', '1.8.1', 'slick.min.css'),
  ('slick-carousel', '1.8.1', 'slick-theme.min.css'),

  ('OwlCarousel2', '2.3.4', 'owl.carousel.min.js'),
  ('OwlCarousel2', '2.3.4', 'assets/owl.carousel.min.css'),

  ('lottie-player', '2.0.4', 'lottie-player.js'),

  ('gsap', '3.12.5', 'gsap.min.js'),
];

/// The CDN URL regex patterns as strings, suitable for passing to the
/// native Android interceptor. Each pattern exposes groups 1/2/3 =
/// (library, version, file).
List<String> get cdnPatternStrings =>
    _cdnPatterns.map((p) => p.pattern).toList(growable: false);

/// Extract a canonical cache key from a CDN URL.
/// Returns null if the URL doesn't match any known CDN pattern.
String? cdnCacheKey(String url) {
  for (final pattern in _cdnPatterns) {
    final match = pattern.firstMatch(url);
    if (match == null || match.groupCount < 3) continue;
    final (lib, ver, file) = (match.group(1), match.group(2), match.group(3));
    if (lib == null || ver == null || file == null) continue;
    return '${lib.toLowerCase()}/$ver/$file';
  }
  return null;
}

/// Cache key format: library/version/file
String cdnjsUrl(String cacheKey) {
  return '$_preferredCdnBase/$cacheKey';
}

/// A key the CDN patterns could have read: segments, none of them a step
/// out of the library's directory on cdnjs.
bool isCdnLibraryPath(String cacheKey) =>
    !cacheKey.contains(RegExp(r'[?#\\]')) &&
    cacheKey
        .split('/')
        .every((segment) => segment.isNotEmpty && segment != '.' && segment != '..');

String formatCacheSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

import 'package:flutter/services.dart' show rootBundle;
import 'package:webspace/services/page_js.dart';

/// [PageJs.load] from the app's bundled assets, uncached: each script is read
/// once and kept by [PageJs].
Future<void> loadPageJsAssets() =>
    PageJs.load(read: (path) => rootBundle.loadString(path, cache: false));

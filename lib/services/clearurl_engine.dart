import 'package:webspace/services/external_url_engine.dart';

/// A parsed ClearURLs provider that matches URLs and strips tracking parameters.
class ClearUrlProvider {
  final RegExp urlPattern;
  final bool completeProvider;
  final List<RegExp> rules;
  final List<RegExp> rawRules;
  final List<RegExp> exceptions;
  final List<RegExp> redirections;

  ClearUrlProvider({
    required this.urlPattern,
    this.completeProvider = false,
    this.rules = const [],
    this.rawRules = const [],
    this.exceptions = const [],
    this.redirections = const [],
  });
}

/// The ClearURLs providers a catalog parses to, the built-in redirectors
/// first, and what cleaning a URL with them gives.
final class ClearUrlRules {
  const ClearUrlRules._(this.providers);

  /// No rules, as before a catalog is loaded: every URL is left as it is.
  static const none = ClearUrlRules._([]);

  final List<ClearUrlProvider> providers;

  bool get isEmpty => providers.isEmpty;

  /// [json] as the ClearURLs catalog lays it out, behind the built-in
  /// redirectors; each pattern that is no regular expression is left out
  /// and named in `rejected`.
  static ({ClearUrlRules rules, List<String> rejected}) parse(
      Map<String, dynamic> json) {
    final rejected = <String>[];
    // Built-in providers for known cross-domain redirectors that the
    // upstream ClearURLs catalog misses or under-handles. Prepended
    // BEFORE the downloaded providers so they win the
    // first-match-wins iteration in [clean] — important because
    // the upstream catalog's per-host rules (e.g. for linkedin.com)
    // can strip parameters that those redirectors actually NEED in
    // order to honor the redirect (e.g. linkedin.com/safety/go
    // requires the `trk` parameter; without it the server replies
    // with a 404 page instead of the redirect target).
    //
    // Each redirector is handled via a `redirections` rule that
    // extracts the embedded destination URL directly, so we never
    // even request the redirector — we navigate to the destination
    // ourselves. That sidesteps the upstream parameter-stripping
    // issue entirely.
    final providers = <ClearUrlProvider>[..._builtInRedirectorProviders()];

    final providersRaw = json['providers'];
    if (providersRaw is Map) {
      final providersJson = Map<String, dynamic>.from(providersRaw);
      for (final MapEntry(:key, :value) in providersJson.entries) {
        if (value is! Map) continue;
        final urlPatternStr = value['urlPattern'];
        if (urlPatternStr is! String || urlPatternStr.isEmpty) continue;
        final RegExp urlPattern;
        try {
          urlPattern = RegExp(urlPatternStr, caseSensitive: false);
        } on FormatException catch (e) {
          rejected.add('Error parsing provider "$key": $e');
          continue;
        }
        final rules = _parseRegexList(value['rules']);
        final rawRules = _parseRegexList(value['rawRules']);
        final exceptions = _parseRegexList(value['exceptions']);
        final redirections = _parseRegexList(value['redirections']);
        rejected
          ..addAll(rules.rejected)
          ..addAll(rawRules.rejected)
          ..addAll(exceptions.rejected)
          ..addAll(redirections.rejected);
        providers.add(ClearUrlProvider(
          urlPattern: urlPattern,
          completeProvider: value['completeProvider'] == true,
          rules: rules.patterns,
          rawRules: rawRules.patterns,
          exceptions: exceptions.patterns,
          redirections: redirections.patterns,
        ));
      }
    }

    return (rules: ClearUrlRules._(providers), rejected: rejected);
  }

  static final RegExp _urlRegExp = RegExp(r'^https?://', caseSensitive: false);

  /// Clean a URL by stripping tracking parameters according to these rules.
  /// Returns the cleaned URL, or the original if no changes were made.
  /// Returns an empty string if the URL should be blocked entirely (completeProvider).
  /// Returns the input unchanged if it is not a valid HTTP(S) URL.
  ///
  /// Idempotent (CURL-009): a redirector's target is cleaned too, so the
  /// navigation to the result does not come back with something left to
  /// strip.
  String clean(String url) => _clean(url, hops: 0);

  /// How many redirectors a URL may be wrapped in before it is returned as
  /// unwrapped so far.
  static const _maxRedirectHops = 4;

  String _clean(String url, {required int hops}) {
    if (providers.isEmpty) return url;
    if (!_urlRegExp.hasMatch(url)) return url;

    for (final provider in providers) {
      if (!provider.urlPattern.hasMatch(url)) continue;

      if (provider.exceptions.any((e) => e.hasMatch(url))) continue;

      if (provider.completeProvider) return '';

      for (final redirection in provider.redirections) {
        final match = redirection.firstMatch(url);
        if (match != null && match.groupCount >= 1) {
          final target = match.group(1);
          if (target != null && target.isNotEmpty) {
            final decoded = Uri.decodeComponent(target);
            // The capture group is whatever the matched page put in the
            // redirector's parameter, and callers navigate to what we return.
            // A `javascript:` / `data:` / `file:` target would run in, or
            // read from, the document doing the navigating.
            if (!ExternalUrlParser.isLoadableWebUrl(decoded)) break;
            return hops < _maxRedirectHops
                ? _clean(decoded, hops: hops + 1)
                : decoded;
          }
        }
      }

      var uri = Uri.tryParse(url);
      if (uri == null) continue;

      // Every value of a repeated key: `queryParameters` keeps one of them.
      if (uri.queryParametersAll.isNotEmpty) {
        final cleanedParams =
            Map<String, List<String>>.from(uri.queryParametersAll);
        cleanedParams.removeWhere(
            (key, _) => provider.rules.any((rule) => rule.hasMatch(key)));

        if (cleanedParams.length != uri.queryParametersAll.length) {
          if (cleanedParams.isEmpty) {
            uri = uri.replace(query: '');
            url = uri.toString();
            // Remove trailing '?' left by empty query
            if (url.endsWith('?')) {
              url = url.substring(0, url.length - 1);
            }
          } else {
            uri = uri.replace(queryParameters: cleanedParams);
            url = uri.toString();
          }
        }
      }

      for (final rawRule in provider.rawRules) {
        url = url.replaceAll(rawRule, '');
      }
    }

    return url;
  }

  /// Built-in providers for cross-domain redirector URLs. Each one
  /// matches a known redirector pattern and extracts the embedded
  /// destination URL via `redirections`. ClearURLs upstream covers
  /// some of these but not all, and where it does cover them it
  /// sometimes only strips tracking parameters from the redirector
  /// URL itself rather than extracting the destination — which on
  /// `linkedin.com/safety/go` breaks the redirect because LinkedIn's
  /// server requires the `trk` parameter to honor the request.
  ///
  /// Adding these as built-ins (rather than pushing upstream) lets
  /// them ship without waiting for catalog updates.
  static List<ClearUrlProvider> _builtInRedirectorProviders() {
    return [
      // LinkedIn outbound-link redirector. Used in messaging,
      // articles, posts, notifications. Format:
      //   https://www.linkedin.com/safety/go?url=<encoded-target>&trk=...&...
      // ClearURLs upstream's linkedin provider strips `trk`, which
      // breaks safety/go's server-side redirect — we extract the
      // destination directly instead.
      ClearUrlProvider(
        urlPattern: RegExp(
          r'^https?://([\w-]+\.)*linkedin\.com/safety/go(\?|$)',
          caseSensitive: false,
        ),
        redirections: [
          RegExp(r'\?(?:.*&)?url=([^&#]+)', caseSensitive: false),
        ],
      ),
      // Google search outbound-link redirector. Format:
      //   https://www.google.com/url?q=<encoded-target>&sa=...
      // Also reachable as `google.<tld>/url` for regional Google.
      ClearUrlProvider(
        urlPattern: RegExp(
          r'^https?://([\w-]+\.)*google\.[a-z.]+/url(\?|$)',
          caseSensitive: false,
        ),
        redirections: [
          RegExp(r'\?(?:.*&)?q=([^&#]+)', caseSensitive: false),
        ],
      ),
      // DuckDuckGo search outbound-link redirector. Format:
      //   https://duckduckgo.com/l/?uddg=<encoded-target>&...
      ClearUrlProvider(
        urlPattern: RegExp(
          r'^https?://([\w-]+\.)*duckduckgo\.com/l/?(\?|$)',
          caseSensitive: false,
        ),
        redirections: [
          RegExp(r'\?(?:.*&)?uddg=([^&#]+)', caseSensitive: false),
        ],
      ),
    ];
  }

  static ({List<RegExp> patterns, List<String> rejected}) _parseRegexList(
      Object? list) {
    final patterns = <RegExp>[];
    final rejected = <String>[];
    if (list is List) {
      for (final item in list) {
        if (item is String && item.isNotEmpty) {
          try {
            patterns.add(RegExp(item, caseSensitive: false));
          } on FormatException catch (e) {
            rejected.add('Invalid regex "$item": $e');
          }
        }
      }
    }
    return (patterns: patterns, rejected: rejected);
  }
}

/// Query keys present in [original] but gone from [cleaned], sorted and
/// comma-joined for display in the protection report.
///
/// Empty when the difference is not expressible as removed keys — a
/// redirection rule swaps the whole URL, and naming the target's leftover
/// parameters there would be a lie about what was stripped.
String strippedParamLabel(String original, {required String cleaned}) {
  if (cleaned.isEmpty || cleaned == original) return '';
  final from = Uri.tryParse(original);
  final to = Uri.tryParse(cleaned);
  if (from == null || to == null) return '';
  if (from.host != to.host || from.path != to.path) return '';
  final kept = to.queryParametersAll.keys.toSet();
  final removed = from.queryParametersAll.keys
      .where((key) => !kept.contains(key))
      .toList()
    ..sort();
  return removed.join(', ');
}

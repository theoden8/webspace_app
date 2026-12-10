import 'dart:async';
import 'package:webspace/platform/host_platform.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/widgets/toast.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'favicon_image.dart';
import '../services/icon_service.dart' show cachedSvgContent, getFaviconUrlStream, getSvgContent, onSvgContentCached, invalidateFaviconFor, faviconInvalidations, faviconsFound, iconImagesFetched, iconRetries, IconUpdate, iconReloads, reloadAllIcons;
import '../services/file_dialog.dart';
import '../services/svg_style_inliner.dart';
import '../services/html_import_storage.dart' show importedFileSite;
import '../services/outbound_http.dart' show OutboundProxy, resolveEffectiveProxy;
import '../services/icon_image_store.dart';
import '../services/site_icon_store.dart';
import '../services/reentry_guard.dart';
import '../services/top_sites_engine.dart' show siteAddress;
import '../services/top_sites_service.dart';
import '../settings/app_prefs.dart';
import '../widgets/datasets.dart' show TopSitesDataset;
import '../widgets/setting_tile.dart' show HintedTitle;
import '../services/url_host.dart';
import '../settings/proxy.dart';
import '../utils/url_utils.dart';
import '../web_view_model.dart' show WebViewModel;
import 'site_settings_qr.dart';

/// Persistent cache for favicon URLs and SVG content
class FaviconUrlCache {
  static const String _prefix = 'favicon_src_';
  // Releases up to v0.3.5 kept icon URLs here, some resolved through
  // third-party icon services (ICON-014), so they are dropped and each icon
  // is found again on its site.
  static const String _retiredPrefix = 'favicon_url_';
  static const String _svgPrefix = 'favicon_svg_';
  static SharedPreferences? _prefs;

  static Future<void> initialize() async {
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().toList()) {
      if (key.startsWith(_retiredPrefix)) await prefs.remove(key);
    }
    onSvgContentCached =
        (url, {required content}) => setSvg(url, svgContent: content);
  }

  /// Forget the prefs and what this session marked missing, as a new process
  /// starts without them.
  @visibleForTesting
  static void resetForTest() {
    _prefs = null;
    _missing.clear();
  }

  static String? get(String siteUrl) =>
      _prefs?.getString('$_prefix$siteUrl');

  static Future<void> set(String siteUrl, {required String faviconUrl}) async {
    _missing.remove(siteUrl);
    await _prefs?.setString('$_prefix$siteUrl', faviconUrl);
  }

  /// Sites whose last icon search this session found nothing, held in memory
  /// only: an icon widget made afresh for one, as a site's opening card is,
  /// knows it from its first frame instead of once its own search ends.
  static final Set<String> _missing = {};

  static bool isMissing(String siteUrl) => _missing.contains(siteUrl);

  static void markMissing(String siteUrl) => _missing.add(siteUrl);

  static String? getSvg(String faviconUrl) =>
      _prefs?.getString('$_svgPrefix$faviconUrl');

  static Future<void> setSvg(String faviconUrl,
      {required String svgContent}) async {
    await _prefs?.setString('$_svgPrefix$faviconUrl', svgContent);
  }

  /// Invalidate cached favicon for a site, triggering re-fetch. The icon the
  /// site's own webview reported goes too unless [keepSiteIcon]: a TLS pin
  /// re-fetches the fetched candidates, it says nothing about the page icon.
  static Future<void> invalidate(String siteUrl,
      {bool keepSiteIcon = false}) async {
    _missing.remove(siteUrl);
    final oldUrl = _prefs?.getString('$_prefix$siteUrl');
    await _prefs?.remove('$_prefix$siteUrl');
    if (oldUrl != null) {
      await _prefs?.remove('$_svgPrefix$oldUrl');
      await IconImageStore.instance.remove(oldUrl);
    }
    if (!keepSiteIcon) await SiteIconStore.instance.remove(siteUrl);
    invalidateFaviconFor(siteUrl);
  }

  /// Drop every cached icon: the URLs and SVGs kept here, the icons sites
  /// reported, and the icon service's memory. Every icon on screen is then
  /// fetched again.
  static Future<void> resetAll() async {
    _missing.clear();
    final prefs = _prefs;
    if (prefs != null) {
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(_prefix) || key.startsWith(_svgPrefix)) {
          await prefs.remove(key);
        }
      }
    }
    await SiteIconStore.instance.clear();
    await IconImageStore.instance.clear();
    reloadAllIcons();
  }
}

/// Whether the add-site preview may run its DNS reachability probe for
/// [host] on the device's own resolver. False as soon as any outbound proxy
/// is configured — the preview is a convenience, and losing it costs the user
/// nothing but a preview card that stays up for a host that turns out not to
/// exist — and never for an overlay name, which only its own network
/// resolves (LEAK-016).
bool addSitePreviewMayResolveLocally(String host) =>
    Host(host).overlay == null &&
    OutboundProxy.app.resolved.type ==
        ProxyType.DEFAULT;

// A site's icon: the page icon the site's own webview produced (ICON-009/013)
// when there is one, else the best its home page declares (ICON-002).
class UnifiedFaviconImage extends StatefulWidget {
  final String url;
  final double size;
  /// Per-site proxy of the site this favicon belongs to. When null (e.g. for
  /// search-suggestion thumbnails with no specific site context), the
  /// app-global outbound proxy applies. When set, [resolveEffectiveProxy]
  /// chooses per-site if explicit, or global if the per-site type is DEFAULT.
  final OutboundProxy proxy;
  /// User-chosen icon bytes (`WebViewModel.customIconPng`). When set, they
  /// render directly and no favicon is fetched for this widget.
  final Uint8List? customIcon;

  /// Whether the resolved favicon URL (and SVG body) may be written to
  /// plaintext SharedPreferences. False for archive-tier sites: a
  /// `favicon_src_<initUrl>` key would name the archived site on disk
  /// after the archive closes (ARCH-001). The in-memory caches still serve
  /// the session either way.
  final bool persist;

  /// What the icon is drawn in, told whether a generic globe stands in for
  /// an icon the site does not have; null draws the icon alone.
  final Widget Function(
    BuildContext context, {
    required bool missing,
    required Widget icon,
  })? frame;

  const UnifiedFaviconImage({
    super.key,
    required this.url,
    required this.size,
    required this.proxy,
    this.customIcon,
    this.persist = true,
    this.frame,
  });

  /// [site]'s own icon: the one the user picked if any, fetched through the
  /// site's proxy, and never written to disk for an archive-tier site.
  UnifiedFaviconImage.site(
    WebViewModel site, {
    super.key,
    required this.size,
    this.frame,
  }) : url = site.initUrl,
       proxy = site.outboundProxy,
       customIcon = site.customIconPng,
       persist = !site.isArchiveTier;

  @override
  State<UnifiedFaviconImage> createState() => _UnifiedFaviconImageState();
}

class _UnifiedFaviconImageState extends State<UnifiedFaviconImage> {
  String? _currentIconUrl;
  String? _svgContent; // Cached SVG content for offline display
  int _currentQuality = 0;
  bool _isLoading = true;
  Stream<IconUpdate>? _iconStream;
  StreamSubscription<IconUpdate>? _iconSub;
  StreamSubscription<String>? _invalidationSub;
  StreamSubscription<String?>? _siteIconSub;
  StreamSubscription<void>? _reloadSub;
  StreamSubscription<String>? _foundSub;
  StreamSubscription<String>? _imageSub;
  StreamSubscription<void>? _retrySub;

  /// Whether the icon's image, or its SVG body, failed to come, so the globe
  /// stands in for it.
  bool _imageFailed = false;
  bool _svgFailed = false;

  /// Counts the image's fetches, so one that failed is made afresh.
  int _imageFetch = 0;

  bool _isSvgUrl(String url) =>
      url.toLowerCase().endsWith('.svg') || url.contains('.svg?');

  @override
  void initState() {
    super.initState();
    // A TLS pin granted after this widget mounted can rescue a favicon
    // fetch that originally died on CERTIFICATE_VERIFY_FAILED — listen
    // for invalidations targeting our URL and reset.
    _invalidationSub = faviconInvalidations.listen((invalidatedUrl) {
      if (invalidatedUrl == widget.url && mounted && widget.customIcon == null) {
        unawaited(FaviconUrlCache.invalidate(widget.url, keepSiteIcon: true));
        _resetAndLoad();
      }
    });
    _reloadSub = iconReloads.listen((_) {
      if (!mounted || widget.customIcon != null) return;
      // Clearing the site icons already restarted a load with nothing shown.
      if (_currentIconUrl == null && _iconStream != null) return;
      setState(_resetAndLoad);
    });
    _foundSub = faviconsFound.listen((siteUrl) {
      if (siteUrl == widget.url) _askAgain();
    });
    _imageSub = iconImagesFetched.listen((iconUrl) {
      if (iconUrl == _currentIconUrl) _askAgain();
    });
    _retrySub = iconRetries.listen((_) => _askAgain());
    _siteIconSub = SiteIconStore.instance.changes.listen((siteUrl) {
      if (!mounted || (siteUrl != null && siteUrl != widget.url)) return;
      if (widget.customIcon != null) return;
      if (SiteIconStore.instance.get(widget.url) != null) {
        setState(() {});
      } else if (_currentIconUrl == null && _iconStream == null) {
        _resetAndLoad();
        setState(() {});
      }
    });
    if (widget.customIcon == null) {
      _loadIcon();
    } else {
      _isLoading = false;
    }
  }

  @override
  void dispose() {
    unawaited(_iconSub?.cancel());
    unawaited(_invalidationSub?.cancel());
    unawaited(_siteIconSub?.cancel());
    unawaited(_reloadSub?.cancel());
    unawaited(_foundSub?.cancel());
    unawaited(_imageSub?.cancel());
    unawaited(_retrySub?.cancel());
    super.dispose();
  }

  @override
  void didUpdateWidget(UnifiedFaviconImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.customIcon, widget.customIcon)) {
      _imageFailed = false;
    }
    if (widget.customIcon != null) return; // build() renders the bytes directly
    if (oldWidget.url != widget.url || oldWidget.customIcon != null) {
      _resetAndLoad();
    } else if (_currentIconUrl != null && FaviconUrlCache.get(widget.url) == null) {
      // Cache was invalidated (e.g. by refresh) — re-fetch
      _resetAndLoad();
    }
  }

  /// Asks again for the step of the icon that did not come: the search, when
  /// it ended with nothing, else the image or SVG body of the URL it found. A
  /// search or a fetch still running brings its own answer.
  void _askAgain() {
    if (!mounted || widget.customIcon != null) return;
    final iconUrl = _currentIconUrl;
    if (iconUrl == null) {
      if (!_isLoading) setState(_resetAndLoad);
    } else if (_isSvgUrl(iconUrl)) {
      if (_svgContent == null) unawaited(_fetchSvgContent(iconUrl));
    } else if (_imageFailed) {
      setState(() {
        _imageFailed = false;
        _imageFetch++;
      });
    }
  }

  void _resetAndLoad() {
    // The previous fetch would keep writing into the reset state and persist
    // its result on done.
    unawaited(_iconSub?.cancel());
    _iconSub = null;
    _currentIconUrl = null;
    _svgContent = null;
    _imageFailed = false;
    _svgFailed = false;
    _currentQuality = 0;
    _isLoading = true;
    _iconStream = null;
    _loadIcon();
  }

  void _loadIcon() {
    if (SiteIconStore.instance.get(widget.url) != null) {
      _isLoading = false;
      return;
    }

    final cachedUrl = FaviconUrlCache.get(widget.url);
    if (cachedUrl != null) {
      _currentIconUrl = cachedUrl;
      _currentQuality = 100;
      _isLoading = false;
      if (_isSvgUrl(cachedUrl)) {
        _svgContent =
            cachedSvgContent(cachedUrl) ?? FaviconUrlCache.getSvg(cachedUrl);
        if (_svgContent == null) unawaited(_fetchSvgContent(cachedUrl));
      } else {
        setState(() {});
      }
      return;
    }

    _startIconStream();
  }

  Future<void> _fetchSvgContent(String url) async {
    final content = await getSvgContent(
      url,
      persistedContent: FaviconUrlCache.getSvg(url),
      proxy: widget.proxy,
      persist: widget.persist,
    );
    if (mounted) {
      setState(() {
        _svgContent = content;
        _svgFailed = content == null;
      });
    }
  }

  void _startIconStream() {
    _iconStream = getFaviconUrlStream(widget.url, proxy: widget.proxy);
    _iconSub = _iconStream!.listen(
      (update) {
        if (mounted && update.quality > _currentQuality) {
          setState(() {
            _currentIconUrl = update.url;
            _currentQuality = update.quality;
            _imageFailed = false;
            _svgFailed = false;
            if (update.isFinal) {
              _isLoading = false;
              if (widget.persist) {
                unawaited(FaviconUrlCache.set(widget.url, faviconUrl: update.url));
              }
            }
          });
          if (_isSvgUrl(update.url)) unawaited(_fetchSvgContent(update.url));
        }
      },
      onDone: () {
        if (!mounted) return;
        setState(() => _isLoading = false);
        final url = _currentIconUrl;
        if (url == null) FaviconUrlCache.markMissing(widget.url);
        if (url != null && widget.persist) {
          unawaited(FaviconUrlCache.set(widget.url, faviconUrl: url));
        }
      },
    );
  }

  /// Whether the globe stands in for an icon the site does not have: its
  /// search ended with none, now or earlier this session, or what it found
  /// failed to draw. While a search runs the site is not yet iconless.
  bool get _missing {
    if (_imageFailed) return true;
    if (widget.customIcon != null ||
        SiteIconStore.instance.get(widget.url) != null) {
      return false;
    }
    final iconUrl = _currentIconUrl;
    if (iconUrl != null) return _isSvgUrl(iconUrl) && _svgFailed;
    return !_isLoading || FaviconUrlCache.isMissing(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    final icon = _icon(context);
    final frame = widget.frame;
    return frame == null ? icon : frame(context, missing: _missing, icon: icon);
  }

  Widget _icon(BuildContext context) {
    Widget fallback(BuildContext context) => Icon(
          Icons.language,
          size: widget.size,
          color: Theme.of(context).colorScheme.primary,
        );
    // The globe drawn where an image failed: the frame learns of it after
    // this frame, since a child's error builder runs inside this build.
    Widget failed(BuildContext context) {
      if (!_imageFailed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_imageFailed) setState(() => _imageFailed = true);
        });
      }
      return fallback(context);
    }
    Widget spinner(BuildContext context) => SizedBox(
          width: widget.size,
          height: widget.size,
          child: CircularProgressIndicator(strokeWidth: 2),
        );

    final bytes = widget.customIcon ?? SiteIconStore.instance.get(widget.url);
    if (bytes != null) {
      return Image.memory(
        bytes,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
        errorBuilder: (context, _, _) => failed(context),
      );
    }

    final iconUrl = _currentIconUrl;
    if (iconUrl == null) {
      // A site known to have no icon shows the globe while it is asked again.
      return _isLoading && !FaviconUrlCache.isMissing(widget.url)
          ? spinner(context)
          : fallback(context);
    }
    if (!_isSvgUrl(iconUrl)) {
      return KeyedSubtree(
        key: ValueKey(_imageFetch),
        child: faviconNetworkImage(
          url: iconUrl,
          size: widget.size,
          proxy: widget.proxy,
          persist: widget.persist,
          placeholder: spinner,
          error: failed,
        ),
      );
    }
    final svg = _svgContent;
    // SVG not cached yet — show placeholder, never use SvgPicture.network
    if (svg == null) return fallback(context);
    return SvgPicture.string(
      inlineSvgStyles(svg, dark: Theme.of(context).brightness == Brightness.dark),
      width: widget.size,
      height: widget.size,
      fit: BoxFit.contain,
    );
  }
}

/// What the address line's dropdown offers: the address as typed, or a
/// popular site that completes it.
sealed class _Hint {
  const _Hint();
}

final class _AddTyped extends _Hint {
  const _AddTyped(this.typed, {required this.host});

  final String typed;
  final String host;
}

final class _Popular extends _Hint {
  const _Popular(this.address);

  final String address;
}

/// A new site's address on one line: typed, or completed from the popular
/// sites in the dropdown beside it, with a QR code and an HTML file at its end
/// as the other ways in, and while it holds an address it can add, an Add
/// button in their place (EDIT-013). Its answer is the map `SiteAddition.site`
/// carries; [onCancel] null leaves out the close button.
class AddSiteLine extends StatefulWidget {
  const AddSiteLine({
    super.key,
    required this.existingUrls,
    required this.onDone,
    required this.onCancel,
    this.initialUrl,
    this.hint,
    this.suggestionsOpen = OptionsViewOpenDirection.down,
  });

  final String? initialUrl;
  final List<String> existingUrls;
  final ValueChanged<Map<String, dynamic>> onDone;
  final VoidCallback? onCancel;

  /// The field's hint; [AppLocalizations.addSiteEnterUrlLabel] when null.
  final String? hint;

  /// Where the dropdown opens: down under a line at the top of a screen, up
  /// over one in the page's bottom slot, the address as typed nearest it.
  final OptionsViewOpenDirection suggestionsOpen;

  bool get _opensUp => suggestionsOpen == OptionsViewOpenDirection.up;

  @override
  State<AddSiteLine> createState() => _AddSiteLineState();
}

class _AddSiteLineState extends State<AddSiteLine> {
  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocus = FocusNode();
  late final Set<String> _added = {
    for (final url in widget.existingUrls) siteAddress(url),
  };

  /// The popular sites list, offered here until it is downloaded or the
  /// offer is dismissed (SUGGEST-012); read before the offer shows, so a
  /// list on disk never flashes it.
  final TopSitesDataset _topSites = TopSitesDataset();
  final ReentryGuard _topSitesDownload = ReentryGuard();
  bool _topSitesRead = false;
  bool _downloadingTopSites = false;
  Timer? _debounceTimer;
  late final Timer _refocus;
  String? _previewUrl;

  @override
  void initState() {
    super.initState();
    _topSites.addListener(_rebuild);
    unawaited(TopSitesService.instance.load().then((_) {
      if (mounted) setState(() => _topSitesRead = true);
    }));
    _urlController.addListener(_onUrlChanged);
    // A menu that opened the line hands focus back to its button as its
    // route goes, after this line's autofocus; the field takes it again.
    _refocus = Timer(Motion.settle, () {
      if (!_urlFocus.hasFocus) _urlFocus.requestFocus();
    });
    if (widget.initialUrl case final url? when url.isNotEmpty) {
      _urlController.text = url;
      WidgetsBinding.instance.addPostFrameCallback((_) => _updatePreview());
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _refocus.cancel();
    _urlController.removeListener(_onUrlChanged);
    _urlController.dispose();
    _urlFocus.dispose();
    _topSites.removeListener(_rebuild);
    _topSites.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  bool get _offerTopSites =>
      _topSitesRead && !_topSites.ready && AppPref.topSitesOffer.value;

  Future<void> _downloadTopSites() async {
    await _topSitesDownload.run(() async {
      final loc = AppLocalizations.of(context);
      setState(() => _downloadingTopSites = true);
      final message = await _topSites.download(loc);
      if (!mounted) return;
      setState(() => _downloadingTopSites = false);
      ScaffoldMessenger.of(context).toast(message);
    });
  }

  void _dismissTopSitesOffer() {
    unawaited(AppPref.topSitesOffer.set(false));
    setState(() {});
    ScaffoldMessenger.of(context)
        .toast(AppLocalizations.of(context).topSitesOfferDismissed);
  }

  /// The popular sites list offered where it is used (SUGGEST-012). Its
  /// actions go under the title once the text is too large to share its row.
  Widget _topSitesOffer(AppLocalizations loc) {
    final title = [
      Icon(Icons.public,
          size: IconSizes.action,
          color: Theme.of(context).colorScheme.primary),
      const SizedBox(width: Spacing.sm),
      Expanded(
        child: HintedTitle(
          loc.topSitesOffer,
          hint: loc.topSitesHint,
          hintTitle: loc.topSitesTitle,
        ),
      ),
    ];
    final actions = [
      if (_downloadingTopSites)
        const SizedBox.square(
          dimension: IconSizes.action,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      else
        TextButton(
          onPressed: () => unawaited(_downloadTopSites()),
          child: Text(loc.appSettingsDownload),
        ),
      IconButton(
        icon: const Icon(Icons.close, size: IconSizes.action),
        tooltip: loc.commonClose,
        onPressed: _downloadingTopSites ? null : _dismissTopSitesOffer,
      ),
    ];
    return Padding(
      padding: EdgeInsetsDirectional.only(
        top: widget._opensUp ? 0 : Spacing.xs,
        bottom: widget._opensUp ? Spacing.xs : 0,
        start: Spacing.md,
      ),
      child: TextSizes.crowded(context)
          ? Column(
              children: [
                Row(children: title),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
              ],
            )
          : Row(children: [...title, ...actions]),
    );
  }

  void _onUrlChanged() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 600), _updatePreview);
  }

  /// Check if a host is an IP address or localhost (no DNS needed)
  bool _isDirectHost(String host) =>
      host == 'localhost' ||
      host.contains(':') || // IPv6
      RegExp(r'^(\d{1,3}\.){3}\d{1,3}$').hasMatch(host); // IPv4

  /// Whether [host] names a site the line can add: a dotted name, an
  /// address, or localhost.
  static bool _addressable(String host) =>
      host.contains('.') || host.contains(':') || host == 'localhost';

  Future<void> _updatePreview() async {
    final uri = Uri.tryParse(ensureUrlScheme(_urlController.text.trim()));
    final host = uri?.host ?? '';
    String? preview;
    if (_addressable(host)) {
      // Skip DNS check for IP addresses, localhost, and whenever an outbound
      // proxy is configured: the probe runs on the device's own resolver, so
      // under Tor it would hand the local resolver and the ISP every site the
      // user is about to add (LEAK-006). The proxy resolves the name itself
      // when the site is actually loaded.
      final resolves = _isDirectHost(host) ||
          !addSitePreviewMayResolveLocally(host) ||
          await hostCanResolve(host);
      if (resolves) preview = '${uri!.scheme}://$host';
    }
    if (mounted && _previewUrl != preview) {
      setState(() => _previewUrl = preview);
    }
  }

  /// The dropdown under the line: the address as typed, when it names a site
  /// not added yet, then the popular sites that complete it (SUGGEST-007).
  List<_Hint> _hints(String text) {
    if (text.trim().isEmpty) return const [];
    return [
      ?_typed(text),
      for (final address in TopSitesService.instance.match(text, added: _added))
        _Popular(address),
    ];
  }

  /// The address as typed, when it names a site not added yet.
  _AddTyped? _typed(String text) {
    final typed = text.trim();
    final url = ensureUrlScheme(typed);
    final host = Uri.tryParse(url)?.host ?? '';
    if (typed.isEmpty || !_addressable(host)) return null;
    if (_added.contains(siteAddress(url))) return null;
    return _AddTyped(typed, host: host);
  }

  void _submit() {
    final typed = _urlController.text.trim();
    if (typed.isEmpty) return;
    widget.onDone({'url': ensureUrlScheme(typed), 'name': ''});
  }

  Future<void> _addByQr() async {
    final decoded = await showSiteSettingsQrApplyDialog(context);
    if (decoded == null || !mounted) return;
    widget.onDone({'qrSettings': decoded});
  }

  Future<void> _importHtmlFile() async {
    try {
      final file = await FileDialog.pickFile(extensions: ['html', 'htm']);
      if (file == null) return;

      final htmlContent = String.fromCharCodes(file.bytes);
      if (!mounted) return;

      final site = importedFileSite(file.name);
      widget.onDone({
        'url': site.url,
        'name': site.name,
        'htmlContent': htmlContent,
      });
    } on FileDialogFailure catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .toast(AppLocalizations.of(context).addSiteImportFailed('$e'));
      }
    } on IOException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .toast(AppLocalizations.of(context).addSiteImportFailed('$e'));
      }
    }
  }

  Widget _hintRow(
    BuildContext context, {
    required _Hint hint,
    required bool highlighted,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final (Widget lead, String label) = switch (hint) {
      _AddTyped(:final host) => (
        Icon(Icons.add, color: theme.colorScheme.primary),
        host,
      ),
      _Popular(:final address) => (
        Icon(Icons.public, color: theme.colorScheme.onSurfaceVariant),
        address,
      ),
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Radii.lg),
      child: Container(
        constraints: const BoxConstraints(
          minHeight: kMinInteractiveDimension,
        ),
        padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
        decoration: BoxDecoration(
          color: highlighted ? theme.focusColor : null,
          borderRadius: BorderRadius.circular(Radii.lg),
        ),
        child: Row(
          children: [
            lead,
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: hint is _AddTyped
                    ? const TextStyle(fontWeight: FontWeight.w600)
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dropdown(
    BuildContext context, {
    required AutocompleteOnSelected<_Hint> onSelected,
    required Iterable<_Hint> hints,
  }) {
    final highlighted = AutocompleteHighlightedOption.of(context);
    final list = hints.toList();
    final up = widget._opensUp;
    return Padding(
      padding: up
          ? const EdgeInsets.only(bottom: Spacing.xs)
          : const EdgeInsets.only(top: Spacing.xs),
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(Radii.xl),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView.builder(
            padding: const EdgeInsets.all(Spacing.xs),
            shrinkWrap: true,
            reverse: up,
            itemCount: list.length,
            itemBuilder: (context, at) => _hintRow(
              context,
              hint: list[at],
              highlighted: at == highlighted,
              onTap: () => onSelected(list[at]),
            ),
          ),
        ),
      ),
    );
  }

  void _picked(_Hint hint) {
    switch (hint) {
      case _AddTyped():
        _submit();
      case _Popular():
        // The pick fills the line; the next Enter, or its own row, adds it.
        unawaited(_updatePreview());
    }
  }

  Widget _field(BuildContext context) {
    final theme = Theme.of(context);
    final loc = AppLocalizations.of(context);
    final preview = _previewUrl;
    final cancel = widget.onCancel;
    // Popular sites complete the address on this device only: no option's
    // icon is fetched (SUGGEST-007).
    return RawAutocomplete<_Hint>(
      textEditingController: _urlController,
      focusNode: _urlFocus,
      optionsBuilder: (value) => _hints(value.text),
      displayStringForOption: (hint) => switch (hint) {
        _AddTyped(:final typed) => typed,
        _Popular(:final address) => address,
      },
      onSelected: _picked,
      optionsViewOpenDirection: widget.suggestionsOpen,
      optionsViewBuilder: (context, onSelected, hints) =>
          _dropdown(context, onSelected: onSelected, hints: hints),
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) =>
          TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.go,
        // A highlighted row answers Enter; with none showing, the line adds
        // what it holds.
        onSubmitted: (text) =>
            _hints(text).isEmpty ? _submit() : onSubmitted(),
        decoration: InputDecoration(
          hintText: widget.hint ?? loc.addSiteEnterUrlLabel,
          prefixIcon: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: SizedBox.square(
              dimension: LibraryStyle.previewIcon,
              child: preview != null
                  ? UnifiedFaviconImage(
                      url: preview,
                      size: LibraryStyle.previewIcon,
                      proxy: OutboundProxy.app,
                    )
                  : Icon(Icons.public,
                      color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // An address to add takes the place of the other ways in, so
              // the line never ends without a way to add what it holds,
              // with the keyboard put away too (EDIT-013).
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) => _typed(value.text) == null
                    ? Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          icon: const Icon(Icons.qr_code_scanner),
                          tooltip: loc.addSiteAddFromQr,
                          onPressed: () => unawaited(_addByQr()),
                        ),
                        IconButton(
                          icon: const Icon(Icons.file_open_outlined),
                          tooltip: loc.addSiteImportFileButton,
                          onPressed: () => unawaited(_importHtmlFile()),
                        ),
                      ])
                    : IconButton.filled(
                        icon: const Icon(Icons.add),
                        tooltip: loc.commonAdd,
                        style: IconButton.styleFrom(
                          backgroundColor: theme.colorScheme.accentIndicator,
                          foregroundColor: theme.colorScheme.onAccentIndicator,
                        ),
                        onPressed: _submit,
                      ),
              ),
              if (cancel != null)
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: loc.commonCancel,
                  onPressed: cancel,
                ),
            ],
          ),
          filled: true,
          fillColor: LibraryStyle.field(theme.brightness),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Radii.xl),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Radii.xl),
            borderSide: BorderSide(
              color: theme.colorScheme.accentIndicator,
              width: 2,
            ),
          ),
          contentPadding: const EdgeInsets.all(Spacing.lg),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final cancel = widget.onCancel;
    return CallbackShortcuts(
      bindings: {
        if (cancel != null)
          const SingleActivator(LogicalKeyboardKey.escape): cancel,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_offerTopSites && widget._opensUp) _topSitesOffer(loc),
          _field(context),
          if (_offerTopSites && !widget._opensUp) _topSitesOffer(loc),
        ],
      ),
    );
  }
}

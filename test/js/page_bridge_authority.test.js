// Structural guard on what page-reachable code is allowed to decide.
//
// Every JS bridge handler and every shim-driven rewrite in the webview layer
// (webview.dart and the files its factory delegates to) is
// reachable from the page — the shims are injected `forMainFrameOnly: false`,
// so a cross-origin iframe can call the handlers directly, and a subframe
// navigation reaches shouldOverrideUrlLoading. Each fact below is call-site
// wiring rather than a testable unit, so a refactor that hands authority back
// to the page fails CI here instead of silently reopening the hole.
//
// Cross-links:
//   openspec/specs/clearurls/spec.md            CURL-014, CURL-015
//   openspec/specs/content-blocker/spec.md      CB-014
//   openspec/specs/dns-blocklist/spec.md        DNS-018
//   openspec/specs/captcha-support/spec.md      CAPTCHA-007/008/009/010
//   openspec/specs/web-camera-access/spec.md    CAM-013 / MIC-013
//   openspec/specs/ip-leakage/spec.md           LEAK-002
//   openspec/specs/per-site-location/spec.md    LOC-011
//   openspec/changes/upstream-webview-defects/specs/nested-url-blocking/spec.md  NESTED-013

const test = require('node:test');
const assert = require('node:assert/strict');
const source = require('./helpers/source');

const { blockAfter, dartFiles } = source;
// Comments blanked so prose describing a call does not count as one.
const read = (rel) => source.code(source.read(rel));

// The factory and the pieces it delegates to, read as one text: every marker
// below is unique across them.
const WEBVIEW = [
  'lib/services/webview.dart',
  'lib/services/captcha_challenge.dart',
  'lib/services/page_handlers.dart',
  'lib/services/frame_origin.dart',
  'lib/services/page_scripts.dart',
  'lib/services/popup_webview.dart',
  'lib/services/headless_site_check.dart',
].map(read).join('\n');

// --- the navigation decision ---------------------------------------------

const NAV = blockAfter(WEBVIEW, 'shouldOverrideUrlLoading: (controller, navigationAction) async {',
  undefined, 'webview.dart');

test('CURL-014/015 + CB-014 + NESTED-013: URL rewrites run only for a vouched top frame', () => {
  const gate = NAV.indexOf('if (frame == NavigationFrame.sub) {');
  assert.notEqual(gate, -1, 'the subframe gate is gone');

  for (const rewrite of ['ClearUrlService.instance.cleanUrl(url)',
    'ContentBlockerService.instance\n              .rewrittenUrl(url']) {
    const at = NAV.indexOf(rewrite);
    assert.notEqual(at, -1, `${rewrite} is gone from shouldOverrideUrlLoading`);
    assert.ok(at > gate,
      `${rewrite} drives a top-frame loadUrl, so it must run below the ` +
      'subframe gate — above it, a cross-origin subframe navigation ' +
      'steers the top document');
    const guard = NAV.slice(NAV.lastIndexOf('if (', at), at);
    assert.ok(guard.includes('frame == NavigationFrame.top'),
      `${rewrite} must be guarded by frame == NavigationFrame.top: where the ` +
      'platform only guessed the main frame (Linux), an iframe\'s own load ' +
      'would otherwise steer the top document');
  }
});

test('CURL-014/015 + CB-014: a rewrite target is scheme-checked before it is loaded', () => {
  const loads = [...NAV.matchAll(/controller\.loadUrl\(/g)];
  assert.ok(loads.length >= 2, 'expected the two rewrite loads');

  // Both rewrite results are attacker-influenced: ClearURLs returns a
  // redirection capture group, $removeparam a filter-list rewrite. Android's
  // loadUrl takes any scheme, so `javascript:` would run in the top document.
  for (const source of ['cleanedUrl', 'rewritten']) {
    const guard = new RegExp(`ExternalUrlParser\\.isLoadableWebUrl\\(${source}\\)`);
    assert.match(NAV, guard,
      `the ${source} rewrite target must be gated on isLoadableWebUrl`);
    const at = NAV.search(guard);
    const load = NAV.indexOf(`inapp.WebUri(${source})`);
    assert.ok(at !== -1 && load !== -1 && at < load,
      `the ${source} guard must precede the loadUrl that consumes it`);
  }
});

test('CAPTCHA-008: the captcha allow comes after the routing decision', () => {
  const override = NAV.indexOf('config.shouldOverrideUrlLoading!(url,');
  const captcha = NAV.indexOf('isCaptchaChallenge(url, siteUrl: config.initialUrl)');
  assert.notEqual(override, -1, 'the shouldOverrideUrlLoading call is gone');
  assert.notEqual(captcha, -1, 'the captcha allow is gone');
  assert.ok(captcha > override,
    'taken first, "is this a captcha URL?" is a way to navigate the parent ' +
    'webview to any origin with the gesture requirement and the ' +
    'cross-domain nested route skipped');
});

test('NESTED-013: the https upgrade reissues only for a vouched top frame', () => {
  const at = NAV.indexOf('WebViewFactory.httpsUpgrade.onNavigation(url,');
  assert.notEqual(at, -1, 'the https upgrade call is gone');
  const call = NAV.slice(at, NAV.indexOf(');', at));
  assert.ok(call.includes('frame == NavigationFrame.top'),
    'the upgrade reissues on the top frame, so it must be enabled only for a '
    + 'frame the platform vouches is the page');
});

test('HTTPS-004: the https upgrade comes after the routing decision', () => {
  const override = NAV.indexOf('config.shouldOverrideUrlLoading!(url,');
  const upgrade = NAV.indexOf('WebViewFactory.httpsUpgrade');
  assert.notEqual(override, -1, 'the shouldOverrideUrlLoading call is gone');
  assert.notEqual(upgrade, -1, 'the https upgrade is gone');
  assert.ok(upgrade > override,
    'taken first, a scheme rewrite re-enters the navigation pipeline with ' +
    'the gesture requirement and the cross-domain nested route already ' +
    'behind it — the same hole CAPTCHA-008 had to close');
});

// The upgrade cancels and reissues, so it is the shape the guard above the
// ClearURLs / $removeparam rewrites exists for: the URL it hands to loadUrl
// must be one the engine produced from the navigation's own URL, never one a
// page supplied.
test('HTTPS-004: the upgraded URL is the engine\'s, not the page\'s', () => {
  assert.match(NAV, /onNavigation\(url,\s*enabled:[^)]*config\.posture\.blocking\.httpsUpgrade,\s*onion:[^)]*config\.posture\.container\.onion\s*:\s*null\)/,
    'the engine must be asked about the navigation URL itself, about the ' +
    'site\'s own setting and about its own onion endpoint (ONION-004)');
  const upgrade = NAV.indexOf('WebViewFactory.httpsUpgrade');
  const load = NAV.indexOf('inapp.WebUri(upgrade.load!)');
  assert.ok(load > upgrade, 'loadUrl must consume what the engine returned');
});

test('CAPTCHA-007: the captcha markers Cloudflare serves per-origin are path-scoped', () => {
  const body = blockAfter(WEBVIEW, 'bool isCaptchaChallenge(String url, {String? siteUrl}) {',
    undefined, 'captcha_challenge.dart');
  assert.ok(!/url\.contains\(/.test(body),
    'a substring test on the whole URL lets any origin claim a challenge ' +
    'with an attacker-chosen query or fragment — match uri.path instead');
  for (const marker of ['cdn-cgi/challenge-platform', 'cf-turnstile']) {
    assert.ok(body.includes(`uri.path.contains('`) && body.includes(marker),
      `${marker} must be matched against uri.path`);
  }
});

// --- the popup ------------------------------------------------------------

test('CAPTCHA-009: the popup webview inherits the parent site posture', () => {
  const body = blockAfter(WEBVIEW, 'static Widget createPopupWebView({', '}) {',
    'webview.dart');
  assert.ok(!/javaScriptEnabled:\s*true/.test(body),
    'the popup must honor the site\'s javascriptEnabled, not hardcode true');
  for (const wiring of [
    'PageScripts.buildPageScripts(parent, own: null)', // the site's shims (test/page_scripts_test.dart)
    'WebViewFactory.bindingFor(parent)',      // the same container + proxy
    'PageHandlers.registerPageHandlers(',     // the Dart side those shims call
  ]) {
    assert.ok(body.includes(wiring),
      `createPopupWebView no longer carries ${wiring}`);
  }
  assert.match(body, /final settings = WebViewFactory\.siteSettings\(\s*binding,\s*posture: parent\.posture,/,
    'the popup must take its native settings from the parent posture, '
    + 'through the builder the site webview uses');
  assert.ok(body.includes('initialSettings: settings,'),
    'the popup must be built with those settings');
  assert.ok(WEBVIEW.includes('PopupWebView.popupParents[windowId] = (config: config, opener: view);'),
    'onCreateWindow must record the requesting webview\'s config so the '
    + 'popup can inherit it');
});

test('SHARE-014: a popup decides capture for itself, as a nested screen does', () => {
  // Not a type: the popup takes the site's whole config, and only its
  // capture store must differ, which the config's type cannot say.
  const body = blockAfter(WEBVIEW, 'static Widget createPopupWebView({', '}) {',
    'webview.dart');
  assert.match(body,
    /InMemoryGrantStore\(\s*parent\.posture\.forNested\(\)\.media,/,
    'a popup\'s page is not the one the user answered for the site: a '
    + 'remembered real grant goes back to asking there, and its answers stay there');
  assert.match(body,
    /PageHandlers\.registerPageHandlers\(\s*controller,\s*config: parent,\s*grants: grants,/,
    'the popup\'s handlers answer from its own store, never the site\'s');
});

test('LIR-034: a foreign tab decides capture as a nested screen of its opener does', () => {
  // Not a type: which store a slot's webview takes is chosen per tab as it
  // builds, from a value (runsForeignTab) no type carries.
  const model = read('lib/web_view_model.dart').replace(/\s+/g, ' ');
  assert.ok(model.includes(
    'final posture = runsForeignTab ? identityPosture.forNested() : identityPosture;'),
    'another domain\'s pages in the opener\'s tab start from the opener\'s nested '
    + 'posture, where a remembered real grant asks again');
  assert.ok(/grants: runsForeignTab \? InMemoryGrantStore\( posture\.media,/.test(model),
    'an answer given in a foreign tab is not saved onto the opener');
});

// --- top-document steering from a subframe --------------------------------

test('NESTED-013: a subframe cannot steer the top document through an external scheme', () => {
  const at = WEBVIEW.indexOf("'External scheme intercepted: scheme=");
  assert.notEqual(at, -1, 'the external-scheme branch is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('return inapp.NavigationActionPolicy.CANCEL;', at));
  // routeExternal refuses anything but a vouched top frame (its own test,
  // test/external_url_engine_test.dart); this holds the caller to pass the
  // navigation's frame and to load only the route it returns.
  assert.match(body, /routeExternal\(externalInfo,\s*hasGesture: hasGesture, frame: frame\)/,
    'the external branch must ask routeExternal with the navigation\'s own frame: '
    + 'it resolves intent:// and x-safari- targets onto the top-frame controller');
  const routed = body.indexOf('case ExternalRouted(');
  const load = body.indexOf('controller.loadUrl(');
  assert.ok(routed !== -1 && (load === -1 || routed < load),
    'the reissued load happens only on the route routeExternal returned');
});

test('NESTED-013: onCreateWindow loads into the top webview only on a gesture', () => {
  const at = WEBVIEW.indexOf('onCreateWindow: (controller, createWindowAction)');
  assert.notEqual(at, -1, 'onCreateWindow is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('onProgressChanged:', at));
  const loads = body.split('controller.loadUrl(').length - 1;
  const gated = (body.match(/if \(allow && hasGesture(?: && !refused\(\w+\))?\) \{/g) || []).length;
  assert.ok(loads > 0, 'no loadUrl in onCreateWindow: the guard has nothing to gate');
  assert.equal(gated, loads,
    'every loadUrl in onCreateWindow must sit under `allow && hasGesture`: a '
    + 'script-driven window.open() must not navigate the top document');
});

// --- web notifications ----------------------------------------------------

/** The body of PageHandlers' static [name], the rule a handler defers to. */
const rule = (name) => {
  const at = WEBVIEW.indexOf(`static Future<bool> ${name}(`);
  assert.notEqual(at, -1, `${name} is gone`);
  return WEBVIEW.slice(at, WEBVIEW.indexOf(';\n', at));
};

test('NOTIF-010 / NOTIF-020: a post from a cross-origin iframe, or a page the site does not own, waits for its own answer', () => {
  const at = WEBVIEW.indexOf("handlerName: 'webNotification'");
  assert.notEqual(at, -1, 'webNotification registration is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData call'),
    'webNotification must use the frame-aware callback: the polyfill is in '
    + 'every frame and any frame can call the handler directly');
  assert.ok(body.includes('requesterOf(controller, config: config, frame: call)')
      && body.includes('if (!await _mayNotify(from, grants: grants)) return null;'),
    'webNotification must judge the calling frame, on the identity the plugin '
    + 'supplies, before posting under the site: the site\'s own document and '
    + 'its same-origin frames post, another origin once it was allowed for '
    + 'itself (PERM-001, PERM-002)');
  const permAt = WEBVIEW.indexOf("handlerName: 'webNotificationRequestPermission'");
  assert.notEqual(permAt, -1, 'webNotificationRequestPermission registration is gone');
  const perm = WEBVIEW.slice(permAt, WEBVIEW.indexOf('addJavaScriptHandler', permAt + 1));
  assert.ok(perm.includes('inapp.JavaScriptHandlerFunctionData call')
      && perm.includes('await _mayNotify(from, grants: grants)'),
    'requestPermission must answer by the same rule as a post');
  const may = rule('_mayNotify');
  assert.ok(may.includes('grants?.notifications(')
      && may.includes('standing: from.standing')
      && may.includes('Future.value(from.standing == Standing.own)'),
    'the rule asks the site\'s grant store, which asks another origin for '
    + 'itself, and where no surface can ask serves the site\'s own documents only');
  assert.ok(!body.includes('args[0][\'siteId\']') && !body.includes("data['siteId']"),
    'the target site is never taken from the page');
});

// --- the site icon ---------------------------------------------------------

test('ICON-011: only the top document can end its own icon round', () => {
  const at = WEBVIEW.indexOf('handlerName: kIconLinksChangedHandler');
  assert.notEqual(at, -1, 'the icon-link handler registration is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData call'),
    'the icon-link handler must use the frame-aware callback');
  assert.ok(body.includes('if (call.isMainFrame) iconEngine.onIconLinksChanged()'),
    'a subframe must not be able to stop the site icon from updating');
});

test('ICON-013: only the top document reports its load and its icon links', () => {
  const loaded = WEBVIEW.indexOf('handlerName: kIconDocumentLoadedHandler');
  assert.notEqual(loaded, -1, 'the load handler registration is gone');
  const loadedBody =
    WEBVIEW.slice(loaded, WEBVIEW.indexOf('addJavaScriptHandler', loaded + 1));
  assert.ok(loadedBody.includes('inapp.JavaScriptHandlerFunctionData call'),
    'the load handler must use the frame-aware callback');
  assert.ok(loadedBody.includes('if (call.isMainFrame) {'),
    'a subframe load must not open the icon gate for the top document');
  assert.ok(loadedBody.includes('.onDocumentLoaded(call.requestUrl.toString())'),
    'the document URL must come from the bridge, not from the page arguments');
  const fetcherBlock = WEBVIEW.lastIndexOf('if (iconFetcher != null) {', loaded);
  assert.ok(fetcherBlock !== -1 &&
      fetcherBlock > WEBVIEW.lastIndexOf('if (iconEngine != null) {', loaded),
    'the load report gates only the fetch path: on Android onReceivedIcon can '
    + 'overtake it, so it cannot open the gate for the webview\'s own icons');
  assert.ok(WEBVIEW.includes('iconEngine == null || iconSource != PageIconSource.declaredLinks'),
    'the fetch path runs only where the declared links are the icon source');

  const links = WEBVIEW.indexOf('handlerName: kIconLinksHandler');
  assert.notEqual(links, -1, 'the icon-links handler registration is gone');
  const linksBody =
    WEBVIEW.slice(links, WEBVIEW.indexOf('addJavaScriptHandler', links + 1));
  assert.ok(linksBody.includes('if (!call.isMainFrame) return null;'),
    'a subframe must not choose what the app fetches as the site icon');
  assert.ok(linksBody.includes('iconEngine.claimIconLinks(documentUrl)'),
    'one fetch per document: a page reporting in a loop must not refetch');
  assert.ok(linksBody.includes('final documentUrl = call.requestUrl.toString();'),
    'the host check must use the bridge URL, which the page cannot forge');
});

test('ICON-013: page icon fetches go through the guarded fetch only', () => {
  const at = WEBVIEW.indexOf('final iconFetcher =');
  assert.notEqual(at, -1, 'the icon fetcher is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf(';\n', WEBVIEW.indexOf('SiteIconFetcher(', at)));
  assert.ok(body.includes('fetchPageIconBytes('),
    'page icon links are page-chosen URLs: fetch them through the guarded path');
  assert.ok(body.includes('proxy: config.posture.container.proxy'),
    "a page icon must go through the site's proxy");
  assert.ok(body.replace(/\s+/g, ' ').includes('pageIconRequestAllowed(config, target: target, documentUrl: documentUrl)'),
    "the site's blockers must see every page icon request");
});

test('ICON-014: the webview icon and the fetched links never run together', () => {
  const at = WEBVIEW.indexOf('onReceivedIcon: iconEngine == null');
  assert.notEqual(at, -1, 'the onReceivedIcon wiring is gone');
  const line = WEBVIEW.slice(at, WEBVIEW.indexOf('\n', at));
  assert.ok(line.includes('iconSource != PageIconSource.webview'),
    'onReceivedIcon must be dropped whenever the declared links are fetched: '
    + 'it can overtake the load report the fetch path relies on');
  assert.ok(WEBVIEW.includes('final iconSource = pageIconSource;'),
    'both paths must read one source, taken once per webview');
  const enable = WEBVIEW.indexOf('SiteIconNative.ensureEnabled()');
  assert.ok(WEBVIEW.slice(WEBVIEW.lastIndexOf('if (', enable), enable)
      .includes('iconSource == PageIconSource.webview'),
    "WebView's favicon downloads are turned on only when its icon is taken");
});

test('ICON-009: popups and the shared page scripts never report a site icon', () => {
  const build = WEBVIEW.indexOf('}) buildPageScripts(WebViewConfig config) {');
  const buildBody = WEBVIEW.slice(build, WEBVIEW.indexOf('\n  }\n', build));
  assert.ok(!buildBody.includes('buildIconLinkWatcherShim'),
    '_buildPageScripts is shared with the popup webview');
  const popup = WEBVIEW.indexOf('static Widget createPopupWebView({');
  const popupBody = WEBVIEW.slice(popup, WEBVIEW.indexOf('\n  }\n', popup));
  assert.ok(!popupBody.includes('onReceivedIcon'),
    'a popup shows another page and must not repaint the site icon');
});

test('LIR-035: only the site\'s top document declares its search', () => {
  const build = WEBVIEW.indexOf('}) buildPageScripts(WebViewConfig config) {');
  const buildBody = WEBVIEW.slice(build, WEBVIEW.indexOf('\n  }\n', build));
  assert.ok(!buildBody.includes('buildSearchLinkWatcherShim'),
    '_buildPageScripts is shared with the popup webview');
  const popup = WEBVIEW.indexOf('static Widget createPopupWebView({');
  const popupBody = WEBVIEW.slice(popup, WEBVIEW.indexOf('\n  }\n', popup));
  assert.ok(!popupBody.includes('kSearchLinksHandler'),
    'a popup shows another page and must not set the site\'s search');
  const at = WEBVIEW.indexOf('handlerName: kSearchLinksHandler,');
  assert.notEqual(at, -1, 'the search link handler is gone');
  const end = WEBVIEW.indexOf('siteSearch.onSearch(found)', at);
  assert.notEqual(end, -1, 'the handler no longer reports what it found');
  const handler = WEBVIEW.slice(at, end);
  assert.ok(handler.includes('if (!call.isMainFrame) return null;'),
    'a subframe can call the handler; its search is not the site\'s');
  assert.ok(handler.includes('pageIconRequestAllowed('),
    'the description is fetched through the site\'s blockers');
  assert.ok(handler.includes('proxy: config.posture.container.proxy'),
    'the description is fetched through the site\'s proxy');
});

// --- the verification popup -----------------------------------------------

test('CAPTCHA-010: the popup webview runs the document checks and stays on the challenge', () => {
  const at = WEBVIEW.indexOf('static Widget createPopupWebView({');
  assert.notEqual(at, -1, 'createPopupWebView is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('\n  }\n', at));
  const settings = blockAfter(WEBVIEW, 'static inapp.InAppWebViewSettings siteSettings(', '}) {',
    'webview.dart');
  assert.ok(body.includes('final settings = WebViewFactory.siteSettings(')
      && body.includes('initialSettings: settings,')
      && settings.includes('..useShouldOverrideUrlLoading = true'),
    'the popup must opt into shouldOverrideUrlLoading or the callback never fires');
  assert.match(body,
    /shouldOverrideUrlLoading: \(_, navigationAction\) async \{\s*final policy = WebViewFactory\.onSiteNavigationPolicy\(parent,\s*navigationAction: navigationAction, popup: kind\);[^}]*\}\s*return policy;/,
    'the popup had no navigation gate: after the first load it went anywhere');
  const gateAt = WEBVIEW.indexOf('static inapp.NavigationActionPolicy onSiteNavigationPolicy(');
  assert.notEqual(gateAt, -1, 'onSiteNavigationPolicy is gone');
  const gate = WEBVIEW.slice(gateAt, WEBVIEW.indexOf('\n  }\n', gateAt));
  for (const check of [
    'judgeNavigation(',
    "requestType: 'document'",
    'navigationAction.isForMainFrame == false',
    'popup?.showsOffSite(url, siteUrl: config.initialUrl)',
  ]) {
    assert.ok(gate.includes(check), `popup gate lacks ${check}`);
  }
  const kindAt = WEBVIEW.indexOf('bool showsOffSite(String url, {required String siteUrl}) =>');
  assert.notEqual(kindAt, -1, 'PopupKind.showsOffSite is gone');
  assert.ok(WEBVIEW.slice(kindAt, WEBVIEW.indexOf('};', kindAt))
      .includes('isCaptchaChallenge(url, siteUrl: siteUrl)'),
    'a popup no longer takes captcha hosts by the site-claimed rule');
  // The path markers only count on the site's own domain, at every caller.
  const callers = WEBVIEW.match(/isCaptchaChallenge\(url\)/g) || [];
  assert.equal(callers.length, 0,
    'isCaptchaChallenge must be called with siteUrl: a bare path marker on any origin is a claim');
});

// NOTIF-016: a background check is the site with no user, so its top
// document stays on the site with no captcha exception, and nothing it asks
// for is granted.
test('NOTIF-016: a headless check stays on the site and is granted nothing', () => {
  const at = WEBVIEW.indexOf('static Future<(HeadlessSiteCheck?, WakeSkip?)> openHeadlessCheck(');
  assert.notEqual(at, -1, 'openHeadlessCheck is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('\n  }\n', at));
  assert.match(body,
    /WebViewFactory\.onSiteNavigationPolicy\(config, navigationAction: navigationAction,\s*popup: null,\s*refusePlainHttp: posture\.blocking\.httpsUpgrade\)/,
    'a headless check must run the on-site navigation gate without the captcha exception');
  assert.match(body,
    /final settings = WebViewFactory\.siteSettings\(\s*binding,\s*posture: posture,[\s\S]*initialSettings: settings,/,
    'a headless check takes its native settings from the site posture, '
    + 'through the builder the site webview uses');
  for (const check of [
    'if (binding.routeUnbound) {\n      return (null, WakeSkip.proxyUnavailable);',
    'return (null, WakeSkip.overlayNeedsProxy);',
    'PageHandlers.registerPageHandlers(',
    'onCreateWindow: (_, _) async => false,',
    'inapp.PermissionResponseAction.DENY',
    'allow: false',
    'WebViewTls.handleServerTrust(null, challenge: challenge, hooks: null)',
    'view: OnHeadless(headless.id),',
  ]) {
    assert.ok(body.includes(check), `headless check lacks ${check}`);
  }
});

// --- the live location fix ------------------------------------------------

test('LOC-011 / LOC-012: a live fix is served to the site\'s own document only', () => {
  const at = WEBVIEW.indexOf("handlerName: 'getRealLocation'");
  assert.notEqual(at, -1, 'getRealLocation registration is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData data'),
    'getRealLocation must use the frame-aware callback: the location shim is '
    + 'injected forMainFrameOnly:false, so a cross-origin iframe can call it '
    + 'directly and skip the Permissions-Policy check');
  const judged = body.indexOf('requesterOf(controller, config: config, frame: data)');
  const read = body.indexOf('CurrentLocationService.getCurrentLocation(');
  assert.ok(judged !== -1 && read > judged,
    'getRealLocation must judge the calling frame before reading the device');
  assert.ok(body.includes('if (!await _mayLocate(from, grants: grants)) {'),
    'only the site\'s own document and its same-origin frames get a fix '
    + 'unasked: a cross-origin frame (LOC-011) and a page the site does not '
    + 'own (LOC-012) get one only once allowed for themselves (PERM-002)');
  const may = rule('_mayLocate');
  assert.ok(may.includes('grants?.location(')
      && may.includes('standing: from.standing')
      && may.includes('Future.value(from.standing == Standing.own)'),
    'the rule asks the site\'s grant store, and where no surface can ask '
    + 'serves the site\'s own documents only');
  assert.ok(body.includes("'status': 'permission_denied'"),
    'a refused frame must see PERMISSION_DENIED, what an undelegated iframe '
    + 'gets in a browser');
});

test('PASSKEY-004: the origin asserted to Credential Manager is the bridge\'s, not the page\'s', () => {
  const at = WEBVIEW.indexOf("handlerName: 'webauthnRequest'");
  assert.notEqual(at, -1, 'webauthnRequest registration is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData data'),
    'webauthnRequest must use the frame-aware callback: the origin it asserts '
    + 'is what a provider signs for, so it must come from the plugin preamble');
  assert.ok(body.includes('frameOrigin: data.origin.toString()'),
    'the asserted origin must be the frame origin the bridge captured');
  assert.ok(body.includes('isMainFrame: data.isMainFrame'),
    'the frame check must use the bridge\'s isMainFrame');
  assert.ok(body.includes('topUrl: (await controller.getUrl())?.toString()'),
    'a main frame must still match the document the webview shows');
  assert.ok(!/request\['origin'\]|args\[\d\]\['origin'\]/.test(body),
    'nothing the page passes may be read as the origin: any page could '
    + 'otherwise ask for another site\'s passkey');
  assert.ok(body.includes('PasskeyEngine.plan('),
    'every request must pass the engine\'s origin, frame and rpId checks '
    + 'before reaching the native plugin');
  const plan = body.indexOf('PasskeyEngine.plan(');
  const native = body.indexOf('PasskeyNative.run(');
  assert.ok(plan !== -1 && native !== -1 && plan < native,
    'the native call must come after the plan that allows it');

  const cancelAt = WEBVIEW.indexOf("handlerName: 'webauthnCancel'");
  assert.notEqual(cancelAt, -1, 'webauthnCancel registration is gone');
  const cancel = WEBVIEW.slice(cancelAt, WEBVIEW.indexOf(');', cancelAt));
  assert.ok(cancel.includes('inapp.JavaScriptHandlerFunctionData data')
      && cancel.includes('data.origin'),
    'webauthnCancel must key the ceremony by the calling frame\'s origin, or '
    + 'another origin\'s frame in the page can abort it by guessing the id');
});

test('PASSKEY-015: a ceremony cannot hold the gate past its timeout or its page', () => {
  const at = WEBVIEW.indexOf("handlerName: 'webauthnRequest'");
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('PasskeyEngine.runCeremony('),
    'webauthnRequest must send through PasskeyEngine.runCeremony, which '
    + 'cancels a request Credential Manager never answers; without it one '
    + 'stalled request refuses every later one until the app restarts');
  assert.ok(!body.includes('_passkeyGate.begin('),
    'the gate is taken inside runCeremony, not beside it');

  const load = WEBVIEW.indexOf('onLoadStart: (controller, url) async {');
  assert.notEqual(load, -1, 'onLoadStart is gone');
  const loadBody = WEBVIEW.slice(load, load + 1500);
  assert.match(loadBody,
    /passkeyGate\.active[\s\S]*?startsWith\('\$\{ViewKey\.of\(controller\)\}:'\)[\s\S]*?PasskeyNative\.cancel\(/,
    'a main-frame load must cancel the ceremony its webview started, and only that one');
});

// --- the permission prompts ----------------------------------------------

// Every capture kind's bridge is one registration, looped over CaptureKind.
const CAPTURE_BRIDGE = (() => {
  const at = WEBVIEW.indexOf('handlerName: kind.requestHandler');
  assert.notEqual(at, -1, 'the capture bridge registration is gone');
  return WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
})();

test('CAM-013 / MIC-013: capture prompts name an origin read from the webview (SHARE-013)', () => {
  assert.ok(!CAPTURE_BRIDGE.includes('args'),
    'a capture bridge must not take the origin from the page: the camera and ' +
    'microphone shims are injected forMainFrameOnly:false, so any frame can ' +
    'call the handler directly and name a site it is not');
  assert.ok(CAPTURE_BRIDGE.replace(/\s+/g, ' ').includes('requesterOf(controller, config: config, frame: data)'),
    'a capture bridge must derive the origin from the frame the plugin reports');
  assert.match(WEBVIEW,
    /final origin = FrameOrigin\.ofFrame\(frame\);/,
    'a prompt must name the calling frame as a FrameOrigin the engine supplied, '
    + 'not the document that embeds it and not a page value (PERM-001)');
  assert.match(WEBVIEW,
    /top: frame\.isMainFrame \? origin : await _top\(controller, config: config\)/,
    'a main-frame request is judged by the document that made it, not by '
    + 'whatever the webview navigated to since (PERM-001)');
  assert.match(WEBVIEW,
    /FrameOrigin\.ofTopDocument\(controller, fallbackUrl: config\.initialUrl\)/,
    'a subframe\'s top document is read from the webview through FrameOrigin');
  assert.match(WEBVIEW,
    /ofTopDocument\([\s\S]{0,300}?await controller\.getUrl\(\)\)\?\.toString\(\) \?\? fallbackUrl/,
    'the top document origin is the engine\'s own URL, not a page value');
});

test('CAM-014 / MIC-016: a device grant does not travel to a subframe', () => {
  // The shims are injected forMainFrameOnly:false so a QR scanner in a
  // cross-origin frame is covered — which also puts an ad frame on the same
  // handler. `real` is the one answer that opens the device, and the popup
  // that produced it named the top document.
  assert.ok(CAPTURE_BRIDGE.includes('inapp.JavaScriptHandlerFunctionData data'),
    'a capture bridge must use the frame-aware callback: page script can ' +
    'neither forge isMainFrame nor call the handler around it');
  assert.ok(CAPTURE_BRIDGE.includes('origin: from.origin')
      && CAPTURE_BRIDGE.includes('standing: from.standing'),
    'a capture bridge must hand the frame\'s origin and where it stands to '
    + 'the store');
  // What the store does with them (a real grant short-circuits only for the
  // site's own document, a frame's answer is its origin's and never the
  // site's, coalescing per origin) is held by test/media_grant_engine_test.dart
  // through the store's public type, which catches each as a planted mistake.
});

test('SHARE-018: the screen share bridge serves the top document only', () => {
  const handler = (name) => {
    const at = WEBVIEW.indexOf(`handlerName: ShareHandlers.${name}`);
    assert.notEqual(at, -1, `the ${name} share handler is gone`);
    return WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  };
  for (const name of ['start', 'frame', 'stop']) {
    const body = handler(name);
    assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData data'),
      `${name}: the frame-aware callback, so a frame cannot forge isMainFrame`);
    assert.ok(body.includes('data.isMainFrame'),
      `${name}: a subframe must not start, read or stop the share (SHARE-005)`);
  }
  const start = handler('start').replace(/\s+/g, ' ');
  const ask = start.indexOf('grants.capture(CaptureKind.screenShare');
  const share = start.indexOf('ScreenShare.instance.start(');
  assert.ok(ask !== -1 && share > ask,
    'the start handler asks the site\'s decision (and its on-screen gate) '
    + 'again before Android\'s prompt, so a real answer forged in the page '
    + 'reaches no share (SHARE-010)');
  assert.ok(start.includes('grant.mode != ScreenShareMode.real) return null'),
    'only a real decision starts a share');
  assert.ok(start.includes('realOffered'),
    'a platform that does not offer the real screen starts none');
  assert.ok(/ScreenShare\.instance\.start\([\s\S]*grants\.isSiteActive\(\)/.test(start),
    'a share the user said yes to after its site left the screen is stopped');
  const frame = handler('frame').replace(/\s+/g, ' ');
  const pull = frame.indexOf('ScreenShare.instance.frame(');
  const gate = 'if (!grants.isSiteActive()) return (await offScreen())';
  assert.ok(frame.indexOf(gate) !== -1 && frame.indexOf(gate) < pull,
    'a pull from a page whose site is off screen ends the share: the owner\'s '
    + 'site is the one the page runs as, which in a hosted tab is not the slot');
  assert.ok(frame.indexOf(gate, pull) > pull,
    'a frame taken after the site left shows what replaced it, and is not handed over');
});

test('SHARE-017: a main-frame load ends the share its webview started', () => {
  const load = WEBVIEW.indexOf('onLoadStart: (controller, url) async {');
  const loadBody = WEBVIEW.slice(load, load + 2000);
  assert.match(loadBody, /ScreenShare\.instance\.endView\(ViewKey\.of\(controller\)\)/,
    'the document the user allowed is gone, and its successor has not asked');
  const unmount = WEBVIEW.slice(WEBVIEW.indexOf('final scoped = ControllerScope('));
  assert.match(unmount.slice(0, 800), /ScreenShare\.instance\.endView\(key\)/,
    'a view that unmounts (a nested screen closed mid-share) ends its share');
  const popup = read('lib/services/popup_webview.dart');
  assert.match(popup,
    /onLoadStart: \(controller, _\) \{[\s\S]*?ScreenShare\.instance\.endView\(ViewKey\.of\(controller\)\)/,
    'a popup\'s next document does not inherit its share');
  assert.match(popup, /onUnmount: \(\) \{[\s\S]*?ScreenShare\.instance\.endView\(key\)/,
    'a closed popup ends its share');
  const model = read('lib/web_view_model_pause.dart');
  assert.match(model,
    /Future<void> stopRealCapture\(\) async \{\s*await ScreenShare\.instance\.endSite\(siteId\);/,
    'the deactivation stop ends the share itself, not through the page');
});

test('BGAUDIO-008: only a main frame takes the notification off a main frame', () => {
  const at = WEBVIEW.indexOf("handlerName: 'wsMediaSession'");
  assert.notEqual(at, -1, 'the wsMediaSession handler is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(body.includes('inapp.JavaScriptHandlerFunctionData call'),
    'wsMediaSession must use the frame-aware callback: the frame token is ' +
    'minted by the shim, which runs in an ad iframe too');
  assert.ok(body.includes('isMainFrame: call.isMainFrame'),
    'wsMediaSession must report the frame identity, not infer it');
  const svc = read('lib/services/media_session_service.dart');
  assert.match(svc, /if \(!isMainFrame && _active && _ownerIsMainFrame && !sameFrame\) return;/,
    'media_session_service.dart: a subframe claiming playback must not ' +
    'displace the main frame that holds the notification');
});

test('CAM-012 / MIC-012: the capture stop is out of the page\'s reach', () => {
  // The hook is the only thing that ends a device capture on deactivation, and
  // Dart can only reach it by name from the page's own realm. Reachable is
  // fine; replaceable is not, and neither is a registry the page can empty.
  const registry = read('lib/js/_capture_prelude.js');
  assert.match(registry, /writable: false,\s*\n\s*enumerable: false,\s*\n\s*configurable: false,/,
    'the hook must be installed non-writable and non-configurable');
  assert.ok(!/globalThis\.__wsRealTracks\s*=/.test(registry),
    'the device-track list must not be reachable through a global: assigning ' +
    'an empty one used to be a complete bypass');
  assert.ok(!/globalThis\.__wsSyntheticTracks\s*=/.test(registry),
    'the skip list must not be reachable through a global: adding a device ' +
    'track to it used to be a complete bypass');
  assert.match(registry, /if \(track && !isReal\(track\)\)/,
    'markSynthetic must refuse a track already registered as device-backed');
  assert.match(registry, /postMessage\(RELAY, '\*'\)/,
    'the stop must relay to subframes: Dart evaluates in the main frame only, ' +
    'and a subframe granted a device track holds its own registry');
  for (const shim of ['_capture_prelude', 'camera_stream',
    'microphone_stream', 'screen_share']) {
    const src = read(`lib/js/${shim}.js`);
    assert.ok(!src.includes('__wsSyntheticTracks'),
      `${shim}.js must reach the registry through the shared block, not a global`);
  }
});

// --- the blocker bridge ---------------------------------------------------

test('DNS-018: getBlockBloom hands page JS no cross-site host list', () => {
  const at = WEBVIEW.indexOf("handlerName: 'getBlockBloom'");
  assert.notEqual(at, -1, 'the getBlockBloom handler is gone');
  const body = WEBVIEW.slice(at, WEBVIEW.indexOf('addJavaScriptHandler', at + 1));
  assert.ok(!body.includes("map['cache']"),
    'the app-wide domain-decision cache records every host every site ' +
    'requests; any page can call this handler and there is no origin ' +
    'allowlist, so it must not travel in the response');
  assert.ok(!/getDomainCache/.test(body));

  const leakers = dartFiles('lib').filter((f) => read(f).includes('getDomainCache('));
  assert.deepEqual(leakers, [],
    'the raw domain cache accessor is back; use debugDomainCache and keep it '
    + 'off the bridge');
});

test('DNS-018: the bloom consumer no longer seeds its cache from the response', () => {
  assert.ok(!WEBVIEW.includes('var persisted = map.cache;'),
    'the interceptor JS must not read a host list off getBlockBloom');
});

test('PERM-001: every grant is asked for the origin the platform reports', () => {
  // Each page-reachable decision over a site's grants goes through the one
  // reading of who asks; a second way of naming the caller would be a place
  // the page's own word, or the webview's later document, could stand in.
  for (const gone of ['promptOrigin(', 'isTopFrame', 'PageHandlers.sameOrigin(']) {
    assert.ok(!WEBVIEW.includes(gone), `${gone} is back: ask requesterOf / requesterAt`);
  }
  const permission = blockAfter(WEBVIEW, 'onPermissionRequest: grants == null',
    undefined, 'webview.dart');
  assert.equal((permission.match(/PageHandlers\.requesterAt\(controller,/g) || []).length, 2,
    'the platform path judges both the protected-content and the device '
    + 'request through requesterAt');
  assert.ok(permission.includes('standing: from.standing'),
    'protected content must be answered for the standing of who asks');
  const modeAt = WEBVIEW.indexOf('handlerName: device.modeHandler');
  assert.notEqual(modeAt, -1, 'the published mode handler is gone');
  const mode = WEBVIEW.slice(modeAt, WEBVIEW.indexOf('addJavaScriptHandler', modeAt));
  assert.ok(mode.includes('inapp.JavaScriptHandlerFunctionData data')
      && mode.includes('standing: from.standing'),
    'a page the site does not own must not read the site\'s mode');
});

// PERM-001 / R2: the requester's origin is a type, FrameOrigin, that only
// engine frame data or a platform permission request can mint — the probe the
// policy owed, so a handler cannot hand requesterAt/requesterOf a page string.
test('PERM-001: a FrameOrigin is minted only from engine frame data', () => {
  const frameOrigin = read('lib/services/frame_origin.dart');
  assert.match(frameOrigin, /extension type const FrameOrigin\._\(String value\) implements String/,
    'the representation constructor must stay library-private: a public '
    + 'String constructor would let a handler name any origin');
  for (const factory of [
    'FrameOrigin.ofFrame(inapp.JavaScriptHandlerFunctionData frame)',
    'FrameOrigin.ofRequest(inapp.PermissionRequest request)',
    'static Future<FrameOrigin> ofTopDocument(',
  ]) {
    assert.ok(frameOrigin.includes(factory),
      `FrameOrigin's only ways in each read an engine object; ${factory} is gone`);
  }
  const minters = dartFiles('lib').filter((f) =>
    f !== 'lib/services/frame_origin.dart' && read(f).includes('FrameOrigin._('));
  assert.deepEqual(minters, [],
    'FrameOrigin._ is reached only from frame_origin.dart: elsewhere it would '
    + 'mint one from a raw string, which is the hole the type closes');
  const handlers = read('lib/services/page_handlers.dart');
  assert.match(handlers, /required FrameOrigin origin,/,
    'requesterAt must take a FrameOrigin, not a String: the platform permission '
    + 'request supplies it (R2/PERM-001)');
});

// Site info sheet gate (NAV-011).
//
// The sheet names the container a page's webview binds. It is only true if it
// is the one the posture resolved, which the factory binds: the posture holds
// it (`SitePosture.container.containerId`), resolved once by
// `WebViewModel.boundContainerId`. Rung 5 for what is left, that the sheets
// read it there rather than resolving their own; a sheet built from other
// inputs (the raw `incognito`, or the siteId where an archive site binds its
// archiveContainerId) names a container the page does not use, which is worse
// than no sheet.

const test = require('node:test');
const assert = require('node:assert/strict');
const { read, blockAfter, callArgs } = require('./helpers/source');

const webview = read('lib/services/webview.dart');
const model = read('lib/web_view_model.dart');
const main = read('lib/screens/webspace_page.dart');
const nested = read('lib/screens/inappbrowser.dart');

test('the factory binds the container the posture resolved', () => {
  assert.match(webview,
    /static StoreBinding bindingFor\(WebViewConfig config\) => storeBinding\(\s*siteId: config\.posture\.siteId, container: config\.posture\.container\);/);
  const create = blockAfter(webview, 'static StoreBinding storeBinding({',
    '}) {', 'webview.dart');
  assert.match(create, /final containerId = container\.containerId;/,
    'the binding must be the one the posture and the sheet name');
});

// An extension's page runs on the site's store with no webview config of its
// own, so it takes the binding from the same container group the posture
// carries (WEBEXT-021).
test('a surface with no webview config binds the posture\'s container group', () => {
  assert.match(model,
    /StoreBinding storeBinding\(Isolation isolation\) => WebViewFactory\.storeBinding\(\s*siteId: siteId, container: siteContainer\(isolation\)\);/);
  const resolver = blockAfter(model, 'SitePosture sitePosture({', '}) {', 'web_view_model.dart');
  assert.match(resolver, /container: siteContainer\(isolation\),/,
    'the posture and the store binding read one container group');
});

// The model reads the binding before it builds the webview, to know whether
// the container's proxy has to be cleared first (PROXY-029). Read from another
// posture, it would clear, or fail to clear, a container the page never uses.
// The posture is the slot's running identity's, which is the host for a hosted
// tab (LIR-018); a foreign tab's is its nested form, which keeps the container
// (LIR-034).
test('the model reads the binding from the posture of the site webview config', () => {
  assert.match(model, /final identityPosture = id\.sitePosture\(\s*globalUserScripts: globalUserScripts, isolation: hooks\.host\.isolation\(\)\);/);
  assert.match(model, /final posture =\s*runsForeignTab \? identityPosture\.forNested\(\) : identityPosture;/);
  assert.match(read('lib/services/site_posture.dart'),
    /SitePosture forNested\(\) => SitePosture\(\s*siteId: siteId,\s*origins: origins,\s*container: container,/,
    'the nested form keeps the container the binding reads');
  assert.match(
    callArgs(model, model.indexOf('final storeBinding = WebViewFactory.storeBinding(')),
    /^\s*siteId: posture\.siteId, container: posture\.container$/);
  const config = callArgs(model, model.indexOf('WebViewFactory.createWebView('));
  assert.match(config, /posture: posture,/);
});

test('every URL bar offers site info', () => {
  for (const [rel, src] of [['lib/screens/webspace_page.dart', main], ['lib/screens/inappbrowser.dart', nested]]) {
    const calls = [...src.matchAll(/\bUrlBar\(/g)];
    assert.ok(calls.length > 0, `${rel} has no URL bar`);
    for (const m of calls) {
      assert.match(callArgs(src, m.index), /onSiteInfo:/, `a URL bar in ${rel} has no info button`);
    }
  }
});

test('site info is reached from the URL bar only, never a menu', () => {
  for (const [rel, src] of [['lib/screens/webspace_page.dart', main], ['lib/screens/inappbrowser.dart', nested]]) {
    assert.doesNotMatch(src, /value: "siteInfo"/, `${rel} offers site info in a menu`);
    assert.doesNotMatch(src, /case 'siteInfo':/, `${rel} handles a site info menu item`);
  }
});

test('the main sheet names the container the posture resolves', () => {
  // A hosted tab (LIR-018) binds its host's container, so both sides read
  // the slot's running identity rather than the owning site.
  assert.match(model, /final WebViewModel id = runningIdentity;/);
  const group = callArgs(model,
    model.indexOf('SiteContainer siteContainer(Isolation isolation) => ('));
  assert.match(group, /^\s*Isolation isolation$/);
  const record = callArgs(model,
    model.indexOf('=> (', model.indexOf('SiteContainer siteContainer(Isolation isolation)')));
  assert.match(record, /containerId: boundContainerId\(isolation\),/);
  const bar = callArgs(main, main.search(/\bUrlBar\(/));
  assert.match(bar, /onSiteInfo: \(\) => showSiteInfoFor\(context,\s*site: model,/);
  const sheetRel = 'lib/widgets/site_info_sheet.dart';
  const sheet = blockAfter(read(sheetRel), 'Future<void> showSiteInfoFor(', '}) {', sheetRel);
  assert.match(sheet, /final id = site\.runningIdentity;/);
  assert.match(sheet, /containerId: id\.boundContainerId\(isolation\),/);
});

test('the nested sheet reads the posture of the nested webview config', () => {
  const build = blockAfter(nested, '  Widget _createNestedInappWebView() {', null, 'inappbrowser.dart');
  assert.match(build, /final p = widget\.posture;/);
  assert.match(callArgs(build, build.indexOf('config: WebViewConfig(')), /posture: p,/);
  const show = blockAfter(nested, '  void _showSiteInfo() {', null, 'inappbrowser.dart');
  assert.match(show, /final p = widget\.posture;/);
  assert.match(show, /containerId: p\.container\.containerId,/,
    'the nested screen names the container its posture binds, an archived site\'s opaque one too (ARCH-007)');
});

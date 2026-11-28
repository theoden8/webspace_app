// jsdom assertions for the display-mode shim (lib/js/display_mode.js,
// PWA-001), over the fake engine the theme shim's tests use: a webview
// answers `display-mode: browser`, and the shim makes the page see an
// installed app's `standalone` while the rest of a query stays the engine's.

const test = require('node:test');
const assert = require('node:assert/strict');
const { makeDom, runInDom, pageJs } = require('./helpers/load_shim');
const { fakeMediaEngine } = require('./helpers/fake_media_engine');

const SHIM = pageJs('display_mode');
const THEME = pageJs('theme_color_scheme', { theme: 'dark' });

function installed(env = { 'display-mode': 'browser' }, ...scripts) {
  const dom = makeDom();
  const engine = fakeMediaEngine(env);
  dom.window.matchMedia = engine.matchMedia;
  for (const s of scripts.length ? scripts : [SHIM]) runInDom(dom, s);
  return { dom, engine, mm: (q) => dom.window.matchMedia(q) };
}

test('a page is told it runs standalone, not in a browser (PWA-001)', () => {
  const { mm } = installed();
  assert.equal(mm('(display-mode: standalone)').matches, true);
  assert.equal(mm('(display-mode: browser)').matches, false);
  assert.equal(mm('(display-mode: minimal-ui)').matches, false);
  assert.equal(mm('(display-mode: fullscreen)').matches, false);
});

test('the rest of a query stays the engine\'s', () => {
  const { mm, engine } = installed({ 'display-mode': 'browser', 'prefers-contrast': 'more' });
  const q = '(display-mode: standalone) and (prefers-contrast: more)';
  assert.equal(mm(q).matches, true);
  assert.ok(engine.seen.includes('(grid: 0) and (prefers-contrast: more)'),
    `the engine saw ${JSON.stringify(engine.seen)}`);
  engine.set('prefers-contrast', 'no-preference');
  assert.equal(mm(q).matches, false);
  assert.equal(mm('not all and (display-mode: browser)').matches, true);
  assert.equal(mm('(display-mode: fullscreen), (display-mode: standalone)').matches, true);
  assert.equal(mm('( DISPLAY-MODE :  Standalone )').matches, true);
});

test('a query without the feature reaches the engine as written', () => {
  const { mm, engine } = installed({ 'prefers-contrast': 'more' });
  assert.equal(mm('(prefers-contrast: more)').matches, true);
  assert.equal(engine.seen.at(-1), '(prefers-contrast: more)');
});

test('media is the query the page asked, and change listeners reach the engine', () => {
  const { mm, engine } = installed({ 'display-mode': 'browser', 'prefers-contrast': 'more' });
  const q = '(display-mode: standalone) and (prefers-contrast: more)';
  const list = mm(q);
  assert.equal(list.media, q);
  const seen = [];
  list.addEventListener('change', (e) => seen.push(e.matches));
  engine.set('prefers-contrast', 'no-preference');
  assert.deepEqual(seen, [false]);
});

test('an engine that does not answer the stand-ins is answered by name', () => {
  const { mm } = installed({ grid: '1' });
  assert.equal(mm('(display-mode: standalone)').matches, true);
  assert.equal(mm('(display-mode: browser)').matches, false);
});

test('with the theme shim, in either order, both features are answered', () => {
  for (const order of [[THEME, SHIM], [SHIM, THEME]]) {
    const { mm } = installed({ 'display-mode': 'browser', 'prefers-color-scheme': 'light' }, ...order);
    assert.equal(mm('(display-mode: standalone) and (prefers-color-scheme: dark)').matches, true);
    assert.equal(mm('(display-mode: browser)').matches, false);
    assert.equal(mm('(prefers-color-scheme: light)').matches, false);
  }
});

test('matchMedia still reads as native code', () => {
  const { dom } = installed();
  assert.match(dom.window.matchMedia.toString(), /\[native code\]/);
});

// Behavioural tests for the theme-color watcher (lib/js/theme_color_watcher.js,
// PWA-002): what the top document asks the bars to take, once it is parsed
// and each time the page changes it.

const test = require('node:test');
const assert = require('node:assert/strict');
const { makeDom, runInDom, pageJs } = require('./helpers/load_shim');
const { fakeMediaEngine } = require('./helpers/fake_media_engine');

const HANDLER = 'wsThemeColor';
const SHIM = pageJs('theme_color_watcher', { handler: HANDLER });

// A 2D context reads a colour it knows as lowercase `#rrggbb` and leaves its
// fill as it was for one it cannot read, as engines do; jsdom has none.
function fakeCanvas(window) {
  const named = { rebeccapurple: '#663399', white: '#ffffff' };
  window.HTMLCanvasElement.prototype.getContext = function getContext() {
    let fill = '#000000';
    return {
      get fillStyle() { return fill; },
      set fillStyle(v) {
        const s = String(v).trim().toLowerCase();
        if (/^#[0-9a-f]{6}$/.test(s)) fill = s;
        else if (named[s]) fill = named[s];
      },
    };
  };
}

function boot(head, { canvas = true, env } = {}) {
  const dom = makeDom({
    html: `<!doctype html><html><head>${head}</head><body></body></html>`,
  });
  if (canvas) fakeCanvas(dom.window);
  else dom.window.HTMLCanvasElement.prototype.getContext = () => null;
  if (env) dom.window.matchMedia = fakeMediaEngine(env).matchMedia;
  const calls = [];
  dom.window.flutter_inappwebview = {
    callHandler(name, ...args) {
      calls.push({ name, args });
      return Promise.resolve();
    },
  };
  runInDom(dom, SHIM);
  return { dom, calls, colors: () => calls.map((c) => c.args[0]) };
}

const tick = () => new Promise((resolve) => setTimeout(resolve, 10));

test('reports the page\'s theme colour once parsed (PWA-002)', async () => {
  const w = boot('<meta name="theme-color" content="#1A73E8">');
  await tick();
  assert.deepEqual(w.calls, [{ name: HANDLER, args: ['#1a73e8'] }]);
});

test('a page that asks none reports an empty string', async () => {
  const w = boot('<meta name="description" content="#ff0000">');
  await tick();
  assert.deepEqual(w.colors(), ['']);
});

test('the first colour whose media matches wins, through the page\'s matchMedia', async () => {
  const head =
    '<meta name="theme-color" media="(prefers-color-scheme: light)" content="#ffffff">' +
    '<meta name="theme-color" media="(prefers-color-scheme: dark)" content="#202124">';
  assert.deepEqual(boot(head, { env: { 'prefers-color-scheme': 'dark' } }).colors(), ['#202124']);
  assert.deepEqual(boot(head, { env: { 'prefers-color-scheme': 'light' } }).colors(), ['#ffffff']);
});

test('an invalid colour is skipped for the next one', async () => {
  const w = boot(
    '<meta name="theme-color" content="not-a-colour">' +
    '<meta name="THEME-COLOR" content="rebeccapurple">');
  await tick();
  assert.deepEqual(w.colors(), ['#663399']);
});

test('without a 2D context the colour goes as written', async () => {
  const w = boot('<meta name="theme-color" content="rgb(26, 115, 232)">', { canvas: false });
  await tick();
  assert.deepEqual(w.colors(), ['rgb(26, 115, 232)']);
});

test('a change the page makes is reported, an unchanged colour is not', async () => {
  const w = boot('<meta name="theme-color" content="#111111">');
  await tick();
  const doc = w.dom.window.document;
  doc.querySelector('meta[name="theme-color"]').setAttribute('content', '#222222');
  await tick();
  doc.title = 'Inbox';
  doc.body.appendChild(doc.createElement('div'));
  await tick();
  doc.querySelector('meta[name="theme-color"]').remove();
  await tick();
  const added = doc.createElement('meta');
  added.name = 'theme-color';
  added.content = '#333333';
  doc.head.appendChild(added);
  await tick();
  assert.deepEqual(w.colors(), ['#111111', '#222222', '', '#333333']);
});

test('a frame reports nothing: its colour is not its page\'s', async () => {
  const w = boot('<iframe src="about:blank"></iframe>');
  await tick();
  const frame = w.dom.window.document.querySelector('iframe').contentWindow;
  const calls = [];
  frame.flutter_inappwebview = {
    callHandler(name) { calls.push(name); return Promise.resolve(); },
  };
  frame.document.head.innerHTML = '<meta name="theme-color" content="#111111">';
  frame.eval(SHIM);
  await tick();
  assert.deepEqual(calls, []);
});

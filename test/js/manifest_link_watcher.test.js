// Behavioural tests for the manifest-link watcher
// (lib/js/manifest_link_watcher.js, PWA-005): the manifest the top document
// links, resolved by the page, once it is parsed. The app checks and fetches
// it; the script never touches the network.

const test = require('node:test');
const assert = require('node:assert/strict');
const { makeDom, runInDom, pageJs } = require('./helpers/load_shim');

const HANDLER = 'wsManifestLink';
const SHIM = pageJs('manifest_link_watcher', { handler: HANDLER });

function boot(head, { url = 'https://app.example.com/inbox' } = {}) {
  const dom = makeDom({
    url,
    html: `<!doctype html><html><head>${head}</head><body></body></html>`,
  });
  const calls = [];
  const fetches = [];
  dom.window.fetch = (...args) => { fetches.push(args); return new Promise(() => {}); };
  dom.window.flutter_inappwebview = {
    callHandler(name, ...args) {
      calls.push({ name, args });
      return Promise.resolve();
    },
  };
  runInDom(dom, SHIM);
  return { dom, calls, fetches };
}

const tick = () => new Promise((resolve) => setTimeout(resolve, 10));

test('reports the linked manifest once, href resolved by the page (PWA-005)', async () => {
  const w = boot('<link rel="icon" href="/i.png"><link rel="manifest" href="/app.webmanifest">');
  await tick();
  assert.deepEqual(w.calls, [{ name: HANDLER, args: ['https://app.example.com/app.webmanifest'] }]);
  assert.deepEqual(w.fetches, [], 'the app fetches, not the page');
});

test('a rel list naming manifest counts; the first link wins', async () => {
  const w = boot(
    '<link rel="Preload MANIFEST" href="first.json">' +
    '<link rel="manifest" href="second.json">');
  await tick();
  assert.deepEqual(w.calls.map((c) => c.args[0]), ['https://app.example.com/first.json']);
});

test('a page that links none reports nothing', async () => {
  const w = boot('<link rel="stylesheet" href="/s.css">');
  await tick();
  assert.deepEqual(w.calls, []);
});

test('a frame reports nothing: its manifest is not its page\'s', async () => {
  const w = boot('<iframe src="about:blank"></iframe>');
  await tick();
  const frame = w.dom.window.document.querySelector('iframe').contentWindow;
  const calls = [];
  frame.flutter_inappwebview = {
    callHandler(name) { calls.push(name); return Promise.resolve(); },
  };
  frame.document.head.innerHTML = '<link rel="manifest" href="/m.json">';
  frame.eval(SHIM);
  await tick();
  assert.deepEqual(calls, []);
});

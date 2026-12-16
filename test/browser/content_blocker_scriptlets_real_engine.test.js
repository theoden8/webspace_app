// The content blocker's scriptlets in a real engine (CB-026): the script a
// page of the host gets runs before the page's own scripts, under a CSP
// that refuses eval, once per document however many times it is injected,
// and only on the host it was built for.
//
// The page is shaped as a video site's is: its player data parsed from JSON
// in the document and fetched again from the player endpoint, each with ad
// fields. The scriptlet is a stand-in written here (uBO's are GPL-3.0 and
// never committed, LICENSE-002) that prunes fields from JSON.parse and from
// a fetched response's json(), the two places uBO's json-prune and
// json-prune-fetch-response reach. The code reaches the page the way
// PageJs.withCode builds it; puppeteer's evaluateOnNewDocument stands in
// for the platform's document-start user script, which a page's CSP does
// not govern.

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const { setupBrowser, requireBrowser } = require('./helpers/launch');
const { pageJsWithCode } = require('../js/helpers/page_js');
const { scriptOf } = require('../js/helpers/script_of');

const PLAYER = {
  videoDetails: { videoId: 'x', title: 'A video' },
  adPlacements: [{ kind: 'preroll' }, { kind: 'midroll' }],
  playerAds: [{ kind: 'overlay' }],
};

// The page's own script: what it parses and fetches, whether a scriptlet
// ran before it, and whether its CSP lets an eval through.
function watchPage() {
  window.__ranBefore = window.__scriptletRuns || 0;
  window.__inline = JSON.parse(document.getElementById('player').textContent);
  try {
    eval('1');
    window.__eval = 'ran';
  } catch (e) {
    window.__eval = 'refused';
  }
  window.__fetched = fetch('/youtubei/v1/player').then((r) => r.json());
}

const PAGE = `<!doctype html>
<html><head><title>watch</title>
<script type="application/json" id="player">${JSON.stringify(PLAYER)}</script>
<script nonce="n0nce">${scriptOf(watchPage)}</script>
</head><body>video</body></html>`;

function start() {
  const server = http.createServer((req, res) => {
    if (req.url.startsWith('/youtubei/v1/player')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(PLAYER));
      return;
    }
    res.writeHead(200, {
      'Content-Type': 'text/html',
      'Content-Security-Policy': "script-src 'nonce-n0nce'; connect-src 'self'",
    });
    res.end(PAGE);
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({
      url: `http://127.0.0.1:${server.address().port}/watch?v=x`,
      close: () => new Promise((r) => server.close(r)),
    }));
  });
}

// A json-prune stand-in, as the engine assembles a scriptlet: the function,
// then its call in a try of its own.
function pruneJson(...paths) {
  globalThis.__scriptletRuns = (globalThis.__scriptletRuns || 0) + 1;
  const prune = (value) => {
    if (value && typeof value === 'object') {
      for (const path of paths) delete value[path];
    }
    return value;
  };
  const parse = JSON.parse;
  JSON.parse = function (...args) { return prune(parse.apply(this, args)); };
  const json = Response.prototype.json;
  Response.prototype.json = function () { return json.call(this).then(prune); };
}

const CODE = `${pruneJson}\ntry { pruneJson("adPlacements", "playerAds"); } catch ( e ) { }`;

function scriptletScript(host) {
  return pageJsWithCode('content_blocker_scriptlets', {
    code: CODE,
    config: { host, mark: '__wsScriptletsTest' },
  });
}

const browser = setupBrowser();
let server;

test.before(async () => { server = await start(); });
test.after(async () => { if (server) await server.close(); });

async function load(scripts) {
  const page = await browser.browser.newPage();
  for (const script of scripts) await page.evaluateOnNewDocument(script);
  await page.goto(server.url, { waitUntil: 'load' });
  const seen = await page.evaluate(async () => ({
    inline: Object.keys(window.__inline),
    fetched: Object.keys(await window.__fetched),
    runs: window.__scriptletRuns || 0,
    ranBefore: window.__ranBefore,
    evalResult: window.__eval,
  }));
  await page.close();
  return seen;
}

test('PREMISE: without the scriptlet the page reads its ads, and its CSP '
  + 'refuses eval', async (t) => {
  if (!requireBrowser(browser, t)) return;
  const seen = await load([]);
  assert.deepEqual(seen.inline, ['videoDetails', 'adPlacements', 'playerAds']);
  assert.deepEqual(seen.fetched, ['videoDetails', 'adPlacements', 'playerAds']);
  assert.equal(seen.evalResult, 'refused');
});

test('CB-026: the scriptlet runs before the page and prunes what it parses '
  + 'and fetches', async (t) => {
  if (!requireBrowser(browser, t)) return;
  const seen = await load([scriptletScript('127.0.0.1')]);
  assert.equal(seen.ranBefore, 1, 'the page script ran after the scriptlet');
  assert.deepEqual(seen.inline, ['videoDetails']);
  assert.deepEqual(seen.fetched, ['videoDetails']);
});

test('CB-026: injected at document start and again at load start, it runs '
  + 'once', async (t) => {
  if (!requireBrowser(browser, t)) return;
  const script = scriptletScript('127.0.0.1');
  const seen = await load([script, script]);
  assert.equal(seen.runs, 1);
  assert.deepEqual(seen.fetched, ['videoDetails']);
});

test('CB-026: a script built for another host does nothing here',
  async (t) => {
    if (!requireBrowser(browser, t)) return;
    const seen = await load([scriptletScript('www.youtube.com')]);
    assert.equal(seen.runs, 0);
    assert.deepEqual(seen.fetched, ['videoDetails', 'adPlacements', 'playerAds']);
  });

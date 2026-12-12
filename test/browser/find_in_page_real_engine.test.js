// Real-Chromium tests for find in page on WebKit (lib/js/find_in_page.js).
//
// The plugin's own find there wrapped every match in a span and posted one
// message per match, text inside <script> and <style> included. On a news
// page whose inline scripts held tens of thousands of one letter, a single
// keystroke posted that many, each rebuilding the page, and the OS killed
// the app. jsdom has no layout, so which text is rendered is asked here.

const test = require('node:test');
const assert = require('node:assert/strict');
const { setupBrowser, requireBrowser, pageJs } = require('./helpers/launch');

const browser = setupBrowser();

const NOISE = 'needle '.repeat(5000);
const PAGE = `<!doctype html><html><head>
<style>/* ${NOISE} */ .x { color: red }</style>
<script>var blob = "${NOISE}";</script>
</head><body>
<p>One Needle here.</p>
<div style="display:none">${NOISE}</div>
<textarea>${NOISE}</textarea>
<noscript>${NOISE}</noscript>
<div style="height:3000px"></div>
<p>two needle and NEEDLE three.</p>
<script type="application/json">{"q":"${NOISE}"}</script>
</body></html>`;

function find(op, { query = '', forward = true } = {}) {
  return pageJs('find_in_page', { op, query, forward });
}

async function open(t, html) {
  if (!requireBrowser(browser, t)) return null;
  const page = await browser.browser.newPage();
  t.after(() => page.close());
  await page.setViewport({ width: 400, height: 600 });
  await page.setContent(html, { waitUntil: 'load' });
  return page;
}

test('NAV-023: counts rendered text only, in one answer, leaving the DOM as it was', async (t) => {
  const page = await open(t, PAGE);
  if (!page) return;
  const before = await page.evaluate(() => document.body.outerHTML);
  const count = await page.evaluate(find('search', { query: 'needle' }));
  assert.deepEqual(count, { active: 0, total: 3 });
  const after = await page.evaluate(() => document.body.outerHTML);
  assert.equal(after, before, 'find splits and wraps no text of the page');
});

test('NAV-023: a single letter on a page full of script text answers with the visible count', async (t) => {
  const page = await open(t, PAGE);
  if (!page) return;
  const count = await page.evaluate(find('search', { query: 'e' }));
  // "One Needle here." holds 6, "two needle and NEEDLE three." 8.
  assert.deepEqual(count, { active: 0, total: 14 });
});

test('NAV-023: stops at 1000 matches', async (t) => {
  const page = await open(t, `<!doctype html><body><p>${'a '.repeat(5000)}</p></body>`);
  if (!page) return;
  const count = await page.evaluate(find('search', { query: 'a' }));
  assert.deepEqual(count, { active: 0, total: 1000 });
});

test('next and previous wrap, and the active match is scrolled to', async (t) => {
  const page = await open(t, PAGE);
  if (!page) return;
  await page.evaluate(find('search', { query: 'needle' }));
  assert.equal(await page.evaluate(() => window.scrollY), 0);
  assert.deepEqual(await page.evaluate(find('next')), { active: 1, total: 3 });
  assert.ok(await page.evaluate(() => window.scrollY) > 1000, 'scrolled to the second match');
  assert.deepEqual(await page.evaluate(find('next')), { active: 2, total: 3 });
  assert.deepEqual(await page.evaluate(find('next')), { active: 0, total: 3 });
  assert.deepEqual(await page.evaluate(find('next', { forward: false })), { active: 2, total: 3 });
});

test('highlights the matches and clear takes them away', async (t) => {
  const page = await open(t, PAGE);
  if (!page) return;
  await page.evaluate(find('search', { query: 'needle' }));
  const sizes = () => page.evaluate(() => ({
    all: CSS.highlights.get('webspace-find')?.size ?? 0,
    active: CSS.highlights.get('webspace-find-active')?.size ?? 0,
  }));
  assert.deepEqual(await sizes(), { all: 3, active: 1 });
  assert.deepEqual(await page.evaluate(find('clear')), { active: 0, total: 0 });
  assert.deepEqual(await sizes(), { all: 0, active: 0 });
  assert.deepEqual(await page.evaluate(find('next')), { active: 0, total: 0 });
});

test('no match answers zero', async (t) => {
  const page = await open(t, PAGE);
  if (!page) return;
  assert.deepEqual(await page.evaluate(find('search', { query: 'haystack' })), { active: 0, total: 0 });
});

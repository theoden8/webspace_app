// Real Chromium, Push API removed as in Android WebView, the user script
// pointed at a local ntfy server, a page that does what apodex.ai does.
const { chromium } = require('playwright');
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { subtle } = globalThis.crypto;

const NTFY = 'http://127.0.0.1:8099';
const script = fs.readFileSync(path.join(__dirname, 'apodex_push_userscript.js'), 'utf8')
  .replace("const SERVER = 'https://ntfy.sh';", `const SERVER = '${NTFY}';`);
const unb64 = (s) => new Uint8Array(Buffer.from(s, 'base64url'));

const page = `<!doctype html><title>apodex test</title><script>
window.flow = async (vapid) => {
  if (!('serviceWorker' in navigator && 'PushManager' in window)) return 'Your browser does not support push notifications';
  const reg = await navigator.serviceWorker.register('/sw.js');
  await navigator.serviceWorker.ready;
  await Notification.requestPermission();
  const key = Uint8Array.from(atob(vapid.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0)).buffer;
  const sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
  return sub.toJSON();
};
window.isOn = async () => !!(await (await navigator.serviceWorker.ready).pushManager.getSubscription());
</script>`;
const site = http.createServer((req, res) => {
  if (req.url === '/sw.js') { res.writeHead(200, { 'content-type': 'text/javascript' }); return res.end('self.addEventListener("push", () => {});'); }
  res.writeHead(200, { 'content-type': 'text/html' }); res.end(page);
});

async function encrypt(sub, plaintext) {
  const curve = { name: 'ECDH', namedCurve: 'P-256' };
  const as = await subtle.generateKey(curve, true, ['deriveBits']);
  const asPublic = new Uint8Array(await subtle.exportKey('raw', as.publicKey));
  const uaPublic = unb64(sub.keys.p256dh);
  const ua = await subtle.importKey('raw', uaPublic, curve, false, []);
  const ecdh = new Uint8Array(await subtle.deriveBits({ name: 'ECDH', public: ua }, as.privateKey, 256));
  const hmac = async (k, d) => new Uint8Array(await subtle.sign('HMAC', await subtle.importKey('raw', k, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']), d));
  const te = new TextEncoder();
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const prkKey = await hmac(unb64(sub.keys.auth), ecdh);
  const ikm = await hmac(prkKey, Buffer.concat([te.encode('WebPush: info\0'), uaPublic, asPublic, Buffer.from([1])]));
  const prk = await hmac(salt, ikm);
  const cek = (await hmac(prk, te.encode('Content-Encoding: aes128gcm\0\x01'))).slice(0, 16);
  const nonce = (await hmac(prk, te.encode('Content-Encoding: nonce\0\x01'))).slice(0, 12);
  const key = await subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv: nonce }, key, Buffer.concat([te.encode(plaintext), Buffer.from([2])])));
  const header = Buffer.alloc(21); Buffer.from(salt).copy(header); header.writeUInt32BE(4096, 16); header[20] = 65;
  return Buffer.concat([header, asPublic, ct]);
}

async function push(sub, payload) {
  const res = await fetch(sub.endpoint, {
    method: 'POST',
    headers: { 'Content-Encoding': 'aes128gcm', 'Content-Type': 'application/octet-stream', TTL: '86400', Urgency: 'normal' },
    body: await encrypt(sub, JSON.stringify(payload)),
  });
  return [res.status, await res.text()];
}

async function open(context, origin) {
  const p = await context.newPage();
  p.on('console', (m) => console.log('  [page]', m.text()));
  await p.goto(origin);
  return p;
}
const notes = (p) => p.evaluate(() => window.__notes);
const waitNotes = async (p, n) => { await p.waitForFunction((k) => window.__notes.length >= k, n, { timeout: 10000 }); return notes(p); };

(async () => {
  await new Promise((r) => site.listen(8098, '127.0.0.1', r));
  const origin = 'http://127.0.0.1:8098/';
  const vapidPair = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
  const vapid = Buffer.from(await subtle.exportKey('raw', vapidPair.publicKey)).toString('base64url');
  const browser = await chromium.launch();
  const context = await browser.newContext();
  await context.addInitScript(() => {
    delete window.PushManager; delete window.PushSubscription; delete window.PushSubscriptionOptions;
    delete ServiceWorkerRegistration.prototype.pushManager;
    window.__notes = [];
    window.Notification = class {
      static get permission() { return 'granted'; }
      static async requestPermission() { return 'granted'; }
      constructor(title, opts) { window.__notes.push({ title, body: opts.body, url: opts.data && opts.data.url }); }
    };
  });
  await context.addInitScript(script);
  let failed = 0;
  const check = async (name, fn) => {
    try { await fn(); console.log('ok   ', name); } catch (e) { failed++; console.log('FAIL ', name, '\n', e.message); }
  };

  let p = await open(context, origin);
  let sub;
  await check('site sees PushManager and subscribes', async () => {
    sub = await p.evaluate((v) => window.flow(v), vapid);
    assert.equal(typeof sub, 'object', String(sub));
    assert.match(sub.endpoint, /^http:\/\/127\.0\.0\.1:8099\/up[A-Za-z0-9]{12}$/);
    assert.equal(await p.evaluate(() => window.isOn()), true);
  });
  await new Promise((r) => setTimeout(r, 1000));
  await check('live push reaches the open page as a notification', async () => {
    const [status, text] = await push(sub, { title: 'New answer', body: 'Your report is ready', data: { url: '/r/1' } });
    assert.equal(status, 200, text);
    const n = await waitNotes(p, 1);
    assert.deepEqual(n, [{ title: 'New answer', body: 'Your report is ready', url: '/r/1' }]);
  });
  await p.close();
  await check('push while the page is closed is caught up on the next load', async () => {
    const [status, text] = await push(sub, { title: 'While away', body: 'queued' });
    assert.equal(status, 200, text);
    p = await open(context, origin);
    const n = await waitNotes(p, 1);
    assert.deepEqual(n.map((x) => x.title), ['While away']);
    assert.equal(await p.evaluate(() => window.isOn()), true, 'switch stays on after reload');
  });
  await check('a second reload does not repeat old notifications', async () => {
    await p.close();
    p = await open(context, origin);
    await new Promise((r) => setTimeout(r, 2000));
    assert.deepEqual(await notes(p), []);
  });
  await check('ntfy stored the body as base64 (the format the script reads)', async () => {
    const topic = sub.endpoint.split('/').pop();
    const lines = (await (await fetch(`${NTFY}/${topic}/json?poll=1`)).text()).trim().split('\n').map((l) => JSON.parse(l));
    assert.ok(lines.every((m) => m.encoding === 'base64'), JSON.stringify(lines[0]).slice(0, 200));
  });
  await browser.close();
  site.close();
  console.log(failed ? `${failed} failed` : 'all passed');
  process.exit(failed ? 1 : 0);
})();

import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const src = readFileSync(new URL('./apodex_push_userscript.js', import.meta.url), 'utf8');
const { subtle } = globalThis.crypto;
const b64u = (b) => Buffer.from(b).toString('base64url');
const unb64 = (s) => new Uint8Array(Buffer.from(s, 'base64url'));

function world(stored) {
  const store = new Map(stored ? [['__wsNtfyPush', JSON.stringify(stored)]] : []);
  const notes = [];
  const sources = [];
  class ServiceWorkerRegistration {}
  class EventSource {
    constructor(url) { this.url = url; sources.push(this); }
    close() { this.closed = true; }
  }
  class Notification {
    static permission = 'granted';
    static async requestPermission() { return 'granted'; }
    constructor(title, opts) { notes.push({ title, ...opts }); }
  }
  const win = {
    crypto: globalThis.crypto, TextEncoder, TextDecoder, DOMException, Uint8Array, ArrayBuffer, DataView,
    btoa, atob, URL, Symbol, Promise, JSON, Object, Array, WeakMap, Math, Date, String, console,
    ServiceWorkerRegistration, EventSource, Notification,
    localStorage: {
      getItem: (k) => (store.has(k) ? store.get(k) : null),
      setItem: (k, v) => store.set(k, String(v)),
      removeItem: (k) => store.delete(k),
    },
    document: { title: 'apodex' },
    location: { hostname: 'www.apodex.ai', href: 'https://www.apodex.ai/', origin: 'https://www.apodex.ai' },
  };
  win.window = win;
  vm.createContext(win);
  vm.runInContext(src, win);
  return { win, notes, sources, store };
}

const deliver = async (w, msg) => {
  w.sources.at(-1).onmessage({ data: JSON.stringify(msg) });
  for (let i = 0; i < 50 && w.notes.length === 0; i++) await new Promise((r) => setTimeout(r, 5));
};

// 1. RFC 8291 Appendix A vector through the script's receive path.
{
  const uaPublic = 'BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4';
  const pub = unb64(uaPublic);
  const stored = {
    topic: 'upTESTTESTTEST', endpoint: 'https://ntfy.sh/upTESTTESTTEST', appKey: 'x', since: '0', seen: [],
    p256dh: uaPublic, auth: 'BTBZMqHH6r4Tts7J_aSIgg',
    priv: { kty: 'EC', crv: 'P-256', d: 'q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94', x: b64u(pub.slice(1, 33)), y: b64u(pub.slice(33)), ext: true },
  };
  const w = world(stored);
  assert.equal(w.sources.length, 1, 'saved subscription opens the stream on load');
  assert.match(w.sources[0].url, /^https:\/\/ntfy\.sh\/upTESTTESTTEST\/sse\?since=0$/);
  const body = 'DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN';
  await deliver(w, { id: 'm1', event: 'message', topic: 'upTESTTESTTEST', encoding: 'base64', message: Buffer.from(unb64(body)).toString('base64') });
  assert.deepEqual(w.notes.map((n) => [n.title, n.body]), [['apodex', 'When I grow up, I want to be a watermelon']]);
  await deliver(w, { id: 'm1', event: 'message', topic: 'upTESTTESTTEST', encoding: 'base64', message: 'AAAA' });
  assert.equal(w.notes.length, 1, 'a redelivered id is ignored');
  console.log('ok 1 RFC 8291 vector decrypts and notifies');
}

// 2. subscribe, then a push encrypted to the new subscription as a server would.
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
  const header = Buffer.alloc(21); salt.forEach((b, i) => { header[i] = b; }); header.writeUInt32BE(4096, 16); header[20] = 65;
  return Buffer.concat([header, asPublic, ct]);
}
{
  const w = world(null);
  const { win } = w;
  assert.ok('PushManager' in win, 'PushManager is defined');
  assert.deepEqual([...win.PushManager.supportedContentEncodings], ['aes128gcm']);
  assert.ok(Object.prototype.hasOwnProperty.call(win.PushSubscription.prototype, 'getKey'));
  assert.ok(Object.prototype.hasOwnProperty.call(win.PushSubscriptionOptions.prototype, 'applicationServerKey'));
  const reg = new win.ServiceWorkerRegistration();
  assert.equal(reg.pushManager, reg.pushManager, 'one manager per registration');
  assert.equal(await reg.pushManager.getSubscription(), null);
  const server = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
  const vapid = new Uint8Array(await subtle.exportKey('raw', server.publicKey));
  await assert.rejects(reg.pushManager.subscribe({ applicationServerKey: vapid }), { name: 'NotAllowedError' });
  const subscription = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: vapid.buffer });
  const json = subscription.toJSON();
  assert.match(json.endpoint, /^https:\/\/ntfy\.sh\/up[A-Za-z0-9]{12}$/);
  assert.equal(new Uint8Array(subscription.getKey('p256dh')).length, 65);
  assert.equal(new Uint8Array(subscription.getKey('auth')).length, 16);
  assert.equal(json.keys.p256dh, b64u(new Uint8Array(subscription.getKey('p256dh'))));
  const again = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64u(vapid) });
  assert.equal(again.endpoint, json.endpoint, 'same key returns the same subscription');
  const other = new Uint8Array(await subtle.exportKey('raw', (await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign'])).publicKey));
  await assert.rejects(reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: other }), { name: 'InvalidStateError' });
  assert.equal((await reg.pushManager.getSubscription()).endpoint, json.endpoint);
  assert.equal(await reg.pushManager.permissionState(), 'granted');
  const topic = json.endpoint.split('/').pop();
  assert.equal(w.sources.length, 1, 'one stream');
  const payload = JSON.stringify({ title: 'New answer', body: 'Your report is ready', data: { url: '/reports/1' } });
  const body = await encrypt(json, payload);
  await deliver(w, { id: 'x1', event: 'message', topic, encoding: 'base64', message: body.toString('base64') });
  assert.deepEqual(w.notes.map((n) => [n.title, n.body, n.data.url]), [['New answer', 'Your report is ready', '/reports/1']]);
  const reloaded = world(JSON.parse(w.store.get('__wsNtfyPush')));
  assert.match(reloaded.sources[0].url, /since=x1$/, 'a reload catches up from the last message');
  assert.equal(await subscription.unsubscribe(), true);
  assert.equal(await reg.pushManager.getSubscription(), null);
  console.log('ok 2 subscribe, push, reload, unsubscribe');
}

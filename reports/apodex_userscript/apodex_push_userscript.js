// Web Push for apodex.ai inside WebSpace, delivered through ntfy.sh.
// Run at document start, on apodex.ai only, with the site's notifications on.
// Pushes arrive while the site's page is loaded; in the background they
// arrive when WebSpace's background check reloads the site (ntfy.sh keeps
// messages for 12 hours).
(() => {
  'use strict';
  if ('PushManager' in window || window.__wsNtfyPush) return;
  if (typeof ServiceWorkerRegistration === 'undefined' || !window.crypto || !crypto.subtle) return;
  window.__wsNtfyPush = true;

  const SERVER = 'https://ntfy.sh';
  const STORE = '__wsNtfyPush';
  const ALNUM = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  const KEY = Symbol('internal');
  const subtle = crypto.subtle;
  const te = new TextEncoder();

  const b64u = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)))
    .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const unb64 = (s) => {
    s = s.replace(/-/g, '+').replace(/_/g, '/');
    s += '='.repeat((4 - (s.length % 4)) % 4);
    return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  };
  const concat = (...parts) => {
    const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
    let at = 0;
    for (const p of parts) { out.set(p, at); at += p.length; }
    return out;
  };
  const hmac = async (key, data) => new Uint8Array(await subtle.sign('HMAC',
    await subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']), data));

  const load = () => {
    try { return JSON.parse(localStorage.getItem(STORE)); } catch (e) { return null; }
  };
  const save = (s) => localStorage.setItem(STORE, JSON.stringify(s));

  function toBytes(v) {
    if (typeof v === 'string') return unb64(v);
    if (v instanceof ArrayBuffer) return new Uint8Array(v.slice(0));
    if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength));
    throw new DOMException('Invalid applicationServerKey', 'InvalidAccessError');
  }

  // RFC 8291 (aes128gcm, RFC 8188 single record).
  async function decrypt(sub, body) {
    const salt = body.slice(0, 16);
    const rs = new DataView(body.buffer, body.byteOffset + 16, 4).getUint32(0);
    const idlen = body[20];
    const asPublic = body.slice(21, 21 + idlen);
    const ct = body.slice(21 + idlen);
    if (rs < 18 || idlen !== 65 || ct.length > rs) throw new Error('not an aes128gcm push message');
    const curve = { name: 'ECDH', namedCurve: 'P-256' };
    const priv = await subtle.importKey('jwk', sub.priv, curve, false, ['deriveBits']);
    const pub = await subtle.importKey('raw', asPublic, curve, false, []);
    const ecdh = new Uint8Array(await subtle.deriveBits({ name: 'ECDH', public: pub }, priv, 256));
    const prkKey = await hmac(unb64(sub.auth), ecdh);
    const ikm = await hmac(prkKey, concat(te.encode('WebPush: info\0'), unb64(sub.p256dh), asPublic, [1]));
    const prk = await hmac(salt, ikm);
    const cek = (await hmac(prk, te.encode('Content-Encoding: aes128gcm\0\x01'))).slice(0, 16);
    const nonce = (await hmac(prk, te.encode('Content-Encoding: nonce\0\x01'))).slice(0, 12);
    const key = await subtle.importKey('raw', cek, 'AES-GCM', false, ['decrypt']);
    const plain = new Uint8Array(await subtle.decrypt({ name: 'AES-GCM', iv: nonce }, key, ct));
    let end = plain.length - 1;
    while (end >= 0 && plain[end] === 0) end--;
    if (end < 0 || plain[end] !== 2) throw new Error('bad padding');
    return new TextDecoder().decode(plain.slice(0, end));
  }

  // apodex's service worker shows {title, body, data: {url}}; a declarative
  // payload nests the same under `notification`; anything else is shown as text.
  function show(text) {
    let title = document.title || location.hostname;
    let opts = { body: text };
    let parsed = null;
    try { parsed = JSON.parse(text); } catch (e) { parsed = null; }
    if (parsed && typeof parsed === 'object') {
      const n = parsed.notification && typeof parsed.notification === 'object' ? parsed.notification : parsed;
      title = n.title || title;
      opts = { body: n.body || '', tag: n.tag, data: n.data || { url: n.navigate || n.url } };
    }
    const note = new Notification(title, opts);
    const url = opts.data && opts.data.url;
    if (url) {
      note.onclick = () => {
        const u = new URL(url, location.href);
        if (u.origin === location.origin) location.href = u.href;
      };
    }
  }

  let chain = Promise.resolve();
  async function receive(raw) {
    const m = JSON.parse(raw);
    const sub = load();
    if (!sub || m.event !== 'message' || m.topic !== sub.topic) return;
    if ((sub.seen || []).includes(m.id)) return;
    let body;
    if (m.attachment && m.attachment.url) {
      body = new Uint8Array(await (await fetch(m.attachment.url)).arrayBuffer());
    } else if (m.encoding === 'base64') {
      body = Uint8Array.from(atob(m.message), (c) => c.charCodeAt(0));
    } else {
      body = te.encode(m.message || '');
    }
    sub.seen = [...(sub.seen || []), m.id].slice(-50);
    sub.lastId = m.id;
    save(sub);
    show(await decrypt(sub, body));
  }

  let source = null;
  function listen(sub) {
    if (source || typeof EventSource === 'undefined') return;
    const since = encodeURIComponent(sub.lastId || sub.since);
    source = new EventSource(`${SERVER}/${sub.topic}/sse?since=${since}`);
    source.onmessage = (e) => {
      chain = chain.then(() => receive(e.data)).catch((err) => console.warn('[ntfy push]', err));
    };
  }

  class PushSubscriptionOptions {
    constructor(k, s) {
      if (k !== KEY) throw new TypeError('Illegal constructor');
      this._s = s;
    }
    get userVisibleOnly() { return true; }
    get applicationServerKey() { return unb64(this._s.appKey).buffer; }
  }

  class PushSubscription {
    constructor(k, s) {
      if (k !== KEY) throw new TypeError('Illegal constructor');
      this._s = s;
    }
    get endpoint() { return this._s.endpoint; }
    get expirationTime() { return null; }
    get options() { return new PushSubscriptionOptions(KEY, this._s); }
    getKey(name) {
      if (name === 'p256dh') return unb64(this._s.p256dh).buffer;
      if (name === 'auth') return unb64(this._s.auth).buffer;
      return null;
    }
    toJSON() {
      return { endpoint: this._s.endpoint, expirationTime: null, keys: { p256dh: this._s.p256dh, auth: this._s.auth } };
    }
    async unsubscribe() {
      const s = load();
      if (!s || s.topic !== this._s.topic) return false;
      localStorage.removeItem(STORE);
      if (source) { source.close(); source = null; }
      return true;
    }
  }

  class PushManager {
    constructor(k) {
      if (k !== KEY) throw new TypeError('Illegal constructor');
    }
    static get supportedContentEncodings() { return Object.freeze(['aes128gcm']); }
    async getSubscription() {
      const s = load();
      if (!s) return null;
      listen(s);
      return new PushSubscription(KEY, s);
    }
    async permissionState() {
      const p = window.Notification ? Notification.permission : 'denied';
      return p === 'default' ? 'prompt' : p;
    }
    async subscribe(options = {}) {
      if (!options.userVisibleOnly) {
        throw new DOMException('Push subscriptions must be user-visible', 'NotAllowedError');
      }
      if (options.applicationServerKey == null) {
        throw new DOMException('applicationServerKey is required', 'NotSupportedError');
      }
      const appKey = toBytes(options.applicationServerKey);
      if (appKey.length !== 65 || appKey[0] !== 4) {
        throw new DOMException('applicationServerKey is not a P-256 public key', 'InvalidAccessError');
      }
      if (!window.Notification) throw new DOMException('Notifications unavailable', 'NotAllowedError');
      if (Notification.permission === 'default') await Notification.requestPermission();
      if (Notification.permission !== 'granted') {
        throw new DOMException('Notification permission not granted', 'NotAllowedError');
      }
      const existing = load();
      if (existing) {
        if (existing.appKey !== b64u(appKey)) {
          throw new DOMException('A subscription with a different applicationServerKey exists', 'InvalidStateError');
        }
        listen(existing);
        return new PushSubscription(KEY, existing);
      }
      const pair = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
      const topic = 'up' + Array.from(crypto.getRandomValues(new Uint8Array(12)), (b) => ALNUM[b % 62]).join('');
      const s = {
        topic,
        endpoint: `${SERVER}/${topic}`,
        appKey: b64u(appKey),
        priv: await subtle.exportKey('jwk', pair.privateKey),
        p256dh: b64u(await subtle.exportKey('raw', pair.publicKey)),
        auth: b64u(crypto.getRandomValues(new Uint8Array(16))),
        since: String(Math.floor(Date.now() / 1000)),
        seen: [],
      };
      save(s);
      listen(s);
      return new PushSubscription(KEY, s);
    }
  }

  const managers = new WeakMap();
  Object.defineProperty(ServiceWorkerRegistration.prototype, 'pushManager', {
    configurable: true,
    enumerable: true,
    get() {
      let m = managers.get(this);
      if (!m) { m = new PushManager(KEY); managers.set(this, m); }
      return m;
    },
  });
  for (const [name, value] of [['PushManager', PushManager], ['PushSubscription', PushSubscription],
    ['PushSubscriptionOptions', PushSubscriptionOptions]]) {
    Object.defineProperty(window, name, { configurable: true, writable: true, value });
  }

  const saved = load();
  if (saved) listen(saved);
})();

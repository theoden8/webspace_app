// Behavioural tests for the per-site anti-fingerprinting shim
// (lib/services/anti_fingerprinting_shim.dart).
//
// jsdom omits real Canvas/WebGL/Audio/Speech engines, so tests that need
// to exercise the shim's wrappers stub the missing constructors with
// inert classes whose methods just record the call. The shim's job is to
// patch prototypes and surface seeded noise — we assert the patch shape
// (wrapper installed, [native code] toString, return value transformed)
// rather than the noise's effect on real engine output, which jsdom
// can't reproduce. Real-engine fingerprint proofing runs under Puppeteer
// + FingerprintJS in test/browser/fingerprint_real_engine.test.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const { JSDOM } = require('jsdom');
const { pageJs } = require('./helpers/load_shim');
const { scriptOf } = require('./helpers/script_of');

// Stubs for browser APIs jsdom omits. Each stub records every call onto
// `window.__calls` so tests can assert the wrapper actually invoked the
// underlying method (apply-and-noise pattern).
function installFpStubs(window) {
  window.__calls = [];
  function record(name, args) { window.__calls.push({ name, args }); }

  // jsdom has no TextMetrics. Model the interface rather than stubbing it:
  // real values live behind prototype getters and the instance carries no own
  // properties, which is what the shim patches and what a test can check.
  class TextMetrics {
    constructor(values) { Object.defineProperty(this, '_v', { value: values }); }
  }
  for (const name of ['width', 'actualBoundingBoxLeft', 'actualBoundingBoxRight',
                      'actualBoundingBoxAscent', 'actualBoundingBoxDescent']) {
    Object.defineProperty(TextMetrics.prototype, name, {
      configurable: true, enumerable: true,
      get() { return this._v[name]; },
    });
  }
  window.TextMetrics = TextMetrics;

  // jsdom returns an empty list for a detached element, so the shim's
  // getClientRects wrapper would have nothing to jitter.
  window.Element.prototype.getClientRects = function() {
    record('el.getClientRects', []);
    return [new window.DOMRect(10, 20, 30, 40), new window.DOMRect(50, 60, 70, 80)];
  };

  // --- WebGL ---
  function WebGLRenderingContext() {}
  WebGLRenderingContext.prototype.getParameter = function(p) {
    record('webgl.getParameter', [p]);
    if (p === 7936 || p === 37445) return 'STUB-VENDOR';
    if (p === 7937 || p === 37446) return 'STUB-RENDERER';
    return null;
  };
  WebGLRenderingContext.prototype.getSupportedExtensions = function() {
    record('webgl.getSupportedExtensions', []);
    return ['STUB_EXT_A', 'STUB_EXT_B', 'STUB_EXT_VENDOR_LEAK'];
  };
  WebGLRenderingContext.prototype.RGBA = 0x1908;
  WebGLRenderingContext.prototype.UNSIGNED_BYTE = 0x1401;
  // Opaque pixels that are a function of their position, as the 2D fake's.
  WebGLRenderingContext.prototype.readPixels = function(x, y, w, h, fmt, type, pixels) {
    record('webgl.readPixels', [x, y, w, h]);
    if (!pixels) return;
    for (let j = 0; j < h; j++) {
      for (let i = 0; i < w; i++) {
        for (let k = 0; k < 4; k++) {
          pixels[(j * w + i) * 4 + k] =
            k === 3 ? 255 : ((x + i) * 31 + (y + j) * 17 + k * 7) % 251;
        }
      }
    }
  };

  // Precision-type enums and a stub that returns GPU-specific ranges — a real
  // GPU reports reduced mediump/lowp ranges, which leak its identity. The shim
  // must overwrite them with the normalized desktop profile. WebGLShaderPrecisionFormat
  // is the interface the shim chains so `instanceof` survives.
  for (const [name, value] of [
    ['LOW_FLOAT', 0x8DF0], ['MEDIUM_FLOAT', 0x8DF1], ['HIGH_FLOAT', 0x8DF2],
    ['LOW_INT', 0x8DF3], ['MEDIUM_INT', 0x8DF4], ['HIGH_INT', 0x8DF5],
    ['FRAGMENT_SHADER', 0x8B30], ['VERTEX_SHADER', 0x8B31],
  ]) {
    WebGLRenderingContext.prototype[name] = value;
  }
  function WebGLShaderPrecisionFormat() {}
  window.WebGLShaderPrecisionFormat = WebGLShaderPrecisionFormat;
  WebGLRenderingContext.prototype.getShaderPrecisionFormat = function(shaderType, precisionType) {
    record('webgl.getShaderPrecisionFormat', [shaderType, precisionType]);
    const hi = precisionType === 0x8DF2 || precisionType === 0x8DF5;
    const o = Object.create(WebGLShaderPrecisionFormat.prototype);
    o.rangeMin = hi ? 127 : 15;
    o.rangeMax = hi ? 127 : 15;
    o.precision = hi ? 23 : 10;
    return o;
  };

  function WebGL2RenderingContext() {}
  WebGL2RenderingContext.prototype = Object.create(WebGLRenderingContext.prototype);
  window.WebGLRenderingContext = WebGLRenderingContext;
  window.WebGL2RenderingContext = WebGL2RenderingContext;

  // --- Canvas 2D context (jsdom returns null without `canvas` npm) ---
  // Replace HTMLCanvasElement.prototype.getContext with a stub that
  // returns a fresh CanvasRenderingContext2D object — our shim then
  // wraps the prototype methods. A canvas is modelled as opaque pixels
  // that are a function of their position, so every read of one pixel
  // sees the same raw value and neighbours differ, as on an edge.
  function pixelsAt(x, y, w, h) {
    const data = new Uint8ClampedArray(w * h * 4);
    for (let j = 0; j < h; j++) {
      for (let i = 0; i < w; i++) {
        for (let k = 0; k < 4; k++) {
          data[(j * w + i) * 4 + k] =
            k === 3 ? 255 : ((x + i) * 31 + (y + j) * 17 + k * 7) % 251;
        }
      }
    }
    return { data, width: w, height: h, colorSpace: 'srgb' };
  }
  function CanvasRenderingContext2D() {}
  CanvasRenderingContext2D.prototype.getImageData = function(x, y, w, h) {
    record('ctx.getImageData', [x, y, w, h]);
    return pixelsAt(x, y, w, h);
  };
  CanvasRenderingContext2D.prototype.putImageData = function(img, dx, dy) {
    record('ctx.putImageData', [dx, dy, this]);
  };
  CanvasRenderingContext2D.prototype.getContextAttributes = function() {
    return { colorSpace: 'srgb' };
  };
  CanvasRenderingContext2D.prototype.measureText = function(text) {
    record('ctx.measureText', [text]);
    return new window.TextMetrics({
      width: 42, actualBoundingBoxLeft: 1, actualBoundingBoxRight: 41,
      actualBoundingBoxAscent: 10, actualBoundingBoxDescent: 2,
    });
  };
  CanvasRenderingContext2D.prototype.fillRect = function() { record('ctx.fillRect', [...arguments]); };
  CanvasRenderingContext2D.prototype.save = function() {};
  CanvasRenderingContext2D.prototype.restore = function() {};
  Object.defineProperty(CanvasRenderingContext2D.prototype, 'fillStyle', {
    configurable: true,
    get() { return this._fillStyle; },
    set(v) { this._fillStyle = v; },
  });
  window.CanvasRenderingContext2D = CanvasRenderingContext2D;
  // jsdom's HTMLCanvasElement.getContext('2d') returns null. Replace it
  // with a stub that returns a real CanvasRenderingContext2D so the
  // shim's nudge-canvas path can fire.
  const HTMLCanvasElement = window.HTMLCanvasElement;
  HTMLCanvasElement.prototype.getContext = function(type) {
    record('canvas.getContext', [type]);
    if (type === '2d') {
      if (!this.__ctx) this.__ctx = new CanvasRenderingContext2D();
      return this.__ctx;
    }
    return null;
  };
  HTMLCanvasElement.prototype.toDataURL = function(type) {
    record('canvas.toDataURL', [type, this]);
    return 'data:image/png;base64,STUB';
  };
  HTMLCanvasElement.prototype.toBlob = function(cb) {
    record('canvas.toBlob', [this]);
    cb && cb(new (window.Blob || function() {})(['stub']));
  };

  // --- Offscreen canvas 2D ---
  function OffscreenCanvasRenderingContext2D() {}
  OffscreenCanvasRenderingContext2D.prototype.measureText = function(text) {
    record('osc.measureText', [text]);
    return new window.TextMetrics(
      { width: 24, actualBoundingBoxAscent: 8, actualBoundingBoxDescent: 1 });
  };
  OffscreenCanvasRenderingContext2D.prototype.getImageData = function(x, y, w, h) {
    record('osc.getImageData', [x, y, w, h]);
    return pixelsAt(x, y, w, h);
  };
  OffscreenCanvasRenderingContext2D.prototype.putImageData = function(img, dx, dy) {
    record('osc.putImageData', [dx, dy, this]);
  };
  OffscreenCanvasRenderingContext2D.prototype.getContextAttributes = function() {
    return { colorSpace: 'srgb' };
  };
  OffscreenCanvasRenderingContext2D.prototype.fillRect = function() {
    record('osc.fillRect', [...arguments]);
  };
  Object.defineProperty(OffscreenCanvasRenderingContext2D.prototype, 'fillStyle', {
    configurable: true,
    get() { return this._fillStyle; },
    set(v) { this._fillStyle = v; },
  });
  window.OffscreenCanvasRenderingContext2D = OffscreenCanvasRenderingContext2D;
  // Width and height are prototype accessors, as on the platform's.
  function OffscreenCanvas(w, h) { this._w = w || 300; this._h = h || 150; }
  for (const [name, key] of [['width', '_w'], ['height', '_h']]) {
    Object.defineProperty(OffscreenCanvas.prototype, name, {
      configurable: true, enumerable: true,
      get() { return this[key]; },
      set(v) { this[key] = v; },
    });
  }
  OffscreenCanvas.prototype.getContext = function(type) {
    record('osc.getContext', [type]);
    if (type === '2d') {
      if (!this.__ctx) this.__ctx = new OffscreenCanvasRenderingContext2D();
      return this.__ctx;
    }
    return null;
  };
  OffscreenCanvas.prototype.convertToBlob = function() {
    record('osc.convertToBlob', [this]);
    return Promise.resolve(new (window.Blob || function() {})(['stub']));
  };
  window.OffscreenCanvas = OffscreenCanvas;

  // --- Audio ---
  function AudioBuffer() {}
  AudioBuffer.prototype.getChannelData = function(ch) {
    record('audio.getChannelData', [ch]);
    const a = new Float32Array(64);
    for (let i = 0; i < a.length; i++) a[i] = 0.5;
    return a;
  };
  AudioBuffer.prototype.copyFromChannel = function(dest, ch, off) {
    record('audio.copyFromChannel', [ch, off]);
    if (dest) for (let i = 0; i < dest.length; i++) dest[i] = 0.25;
  };
  function AnalyserNode() {}
  AnalyserNode.prototype.getFloatFrequencyData = function(arr) {
    record('analyser.getFloatFrequencyData', [arr.length]);
    if (arr) for (let i = 0; i < arr.length; i++) arr[i] = -100;
  };
  AnalyserNode.prototype.getFloatTimeDomainData = function(arr) {
    record('analyser.getFloatTimeDomainData', [arr.length]);
    if (arr) for (let i = 0; i < arr.length; i++) arr[i] = 0.001;
  };
  window.AudioBuffer = AudioBuffer;
  window.AnalyserNode = AnalyserNode;

  // --- Speech ---
  function SpeechSynthesis() {}
  SpeechSynthesis.prototype.getVoices = function() {
    record('speech.getVoices');
    return [{ name: 'STUB', lang: 'en' }];
  };
  window.SpeechSynthesis = SpeechSynthesis;

  // --- document.fonts ---
  Object.defineProperty(window.document, 'fonts', {
    configurable: true,
    value: {
      check: function(font) { record('fonts.check', [font]); return true; },
      ready: Promise.resolve(),
    },
  });

  // jsdom omits window.matchMedia. Provide an always-false stub so the shim's
  // device-dimension wrapper installs over it and any non-device query the
  // wrapper delegates lands here (matches:false).
  if (typeof window.matchMedia !== 'function') {
    window.matchMedia = function matchMedia(query) {
      record('matchMedia', [query]);
      return {
        matches: false, media: query, onchange: null,
        addListener() {}, removeListener() {},
        addEventListener() {}, removeEventListener() {},
        dispatchEvent() { return false; },
      };
    };
  }
}

function makeDom({ url = 'https://example.com/' } = {}) {
  const dom = new JSDOM(
    '<!doctype html><html><head></head><body></body></html>',
    { url, pretendToBeVisual: true, runScripts: 'outside-only' },
  );
  installFpStubs(dom.window);
  return dom;
}

function loadShim(source, options, prepare) {
  const dom = makeDom(options);
  if (prepare) prepare(dom.window);
  dom.window.eval(source);
  return dom;
}

// jsdom's own navigator.plugins is already an empty PluginArray, so a test
// that only reads it back passes whether or not the shim ran. Seeding a
// populated collection first is what makes the assertion able to fail.
function seedPlugins(window) {
  function FakePluginArray() {}
  Object.defineProperty(FakePluginArray.prototype, 'length', {
    configurable: true, enumerable: true,
    get: function() { return this.__entries.length; },
  });
  FakePluginArray.prototype.item = function(i) { return this.__entries[i] || null; };
  FakePluginArray.prototype.namedItem = function(n) {
    return this.__entries.find((e) => e.name === n) || null;
  };
  FakePluginArray.prototype.refresh = function() {};

  function make(entries) {
    const inst = Object.create(FakePluginArray.prototype);
    inst.__entries = entries;
    return inst;
  }
  const navProto = Object.getPrototypeOf(window.navigator);
  for (const [prop, entries] of [
    ['plugins', [{ name: 'PDF Viewer' }, { name: 'Chrome PDF Viewer' }]],
    ['mimeTypes', [{ type: 'application/pdf' }]],
  ]) {
    Object.defineProperty(navProto, prop, {
      configurable: true, enumerable: true, get: () => make(entries),
    });
  }
}

// jsdom's navigator has neither deviceMemory nor getBattery, and neither has
// WebKit. The shim corrects them only where the engine already exposes them,
// so a test of the spoofed value has to model a Chromium engine first, or it
// asserts on the shim's own addition rather than on an override.
function seedChromiumNav(window) {
  const navProto = Object.getPrototypeOf(window.navigator);
  Object.defineProperty(navProto, 'deviceMemory', {
    configurable: true, enumerable: true, get: () => 2,
  });
  Object.defineProperty(navProto, 'getBattery', {
    configurable: true, writable: true,
    value: function getBattery() {
      return Promise.resolve({ charging: false, level: 0.37 });
    },
  });
}

// jsdom's performance has no .memory, and neither does WebKit. Model Chromium:
// a `memory` getter on Performance.prototype returning a fresh object per read
// whose heap fields are getters on the object's prototype (not own), leaking a
// device-class heap limit.
function seedChromiumPerf(window) {
  const perfProto = Object.getPrototypeOf(window.performance);
  const leak = {
    jsHeapSizeLimit: 4294705152, totalJSHeapSize: 55000000, usedJSHeapSize: 47000000,
  };
  const memProto = {};
  for (const k of Object.keys(leak)) {
    Object.defineProperty(memProto, k, {
      enumerable: true, configurable: true, get: () => leak[k],
    });
  }
  Object.defineProperty(perfProto, 'memory', {
    configurable: true, enumerable: true, get: () => Object.create(memProto),
  });
}

// jsdom has no StorageManager. Model a Chromium one: an `estimate` method on
// StorageManager.prototype resolving to a device-specific quota with the
// origin's own usage, reached through navigator.storage.
function seedChromiumStorage(window, { quota = 123456789012, usage = 4242, usageDetails = { indexedDB: 4242 } } = {}) {
  function StorageManager() {}
  Object.defineProperty(StorageManager.prototype, 'estimate', {
    configurable: true, enumerable: true, writable: true,
    value: function estimate() {
      return Promise.resolve({ quota, usage, usageDetails });
    },
  });
  window.StorageManager = StorageManager;
  const sm = new StorageManager();
  Object.defineProperty(Object.getPrototypeOf(window.navigator), 'storage', {
    configurable: true, enumerable: true, get: () => sm,
  });
}

// jsdom has no NetworkInformation. Model desktop Chromium's: values behind
// prototype accessors, an `onchange` slot, and no `type` / `downlinkMax`.
function seedConnection(window) {
  function NetworkInformation() {}
  const real = { effectiveType: '3g', rtt: 275, downlink: 0.4, saveData: true };
  for (const name of Object.keys(real)) {
    Object.defineProperty(NetworkInformation.prototype, name, {
      configurable: true, enumerable: true, get: () => real[name],
    });
  }
  let handler = null;
  Object.defineProperty(NetworkInformation.prototype, 'onchange', {
    configurable: true, enumerable: true,
    get() { return handler; }, set(v) { handler = v; },
  });
  window.__connListeners = [];
  NetworkInformation.prototype.addEventListener = function(type) {
    window.__connListeners.push(type);
  };
  const conn = new NetworkInformation();
  Object.defineProperty(Object.getPrototypeOf(window.navigator), 'connection', {
    configurable: true, enumerable: true, get: () => conn,
  });
}

// Every key reachable on navigator, own and inherited.
function navKeys(navigator) {
  const seen = new Set();
  for (let o = navigator; o; o = Object.getPrototypeOf(o)) {
    for (const k of Object.getOwnPropertyNames(o)) seen.add(k);
  }
  return seen;
}

const ALPHA = pageJs('anti_fingerprinting', { seed: 'alpha-fixture-seed', letterbox: false });
const BETA = pageJs('anti_fingerprinting', { seed: 'beta-fixture-seed', letterbox: false });
const ALPHA_LETTERBOX = pageJs('anti_fingerprinting', { seed: 'alpha-fixture-seed', letterbox: true });

// --- screen.* ---

test('screen.width / screen.height pinned to 1920×1080', () => {
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.screen.width, 1920);
  assert.equal(dom.window.screen.height, 1080);
  assert.equal(dom.window.screen.availWidth, 1920);
  assert.equal(dom.window.screen.availHeight, 1040);
});

test('screen.colorDepth and pixelDepth pinned to 24', () => {
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.screen.colorDepth, 24);
  assert.equal(dom.window.screen.pixelDepth, 24);
});

test('screen overrides land on Screen.prototype, not the instance', () => {
  // An own-property leak would let a fingerprinter detect the shim by
  // walking Object.getOwnPropertyNames(screen).
  const dom = loadShim(ALPHA);
  const own = Object.getOwnPropertyNames(dom.window.screen);
  for (const leaked of ['width', 'height', 'colorDepth', 'pixelDepth']) {
    assert.equal(own.includes(leaked), false,
      `${leaked} leaks as own-property: ${JSON.stringify(own)}`);
  }
});

// --- window position and outer size ---

test('screen available-area origin availLeft/availTop pinned to 0', () => {
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.screen.availLeft, 0);
  assert.equal(dom.window.screen.availTop, 0);
});

// These are own accessor properties of the window global in Chromium and
// WebKit (own data properties in jsdom), not on Window.prototype, so the shim
// redefines them in place on globalThis — a bare read reflects it.
test('window position screenX/Y/Left/Top pinned to 0', () => {
  const w = loadShim(ALPHA).window;
  assert.equal(w.screenX, 0);
  assert.equal(w.screenY, 0);
  assert.equal(w.screenLeft, 0);
  assert.equal(w.screenTop, 0);
});

test('outerWidth/outerHeight mirror the inner viewport', () => {
  const w = loadShim(ALPHA).window;
  assert.equal(w.outerWidth, w.innerWidth);
  assert.equal(w.outerHeight, w.innerHeight);
});

test('outerWidth/outerHeight mirror, not snapshot, a changed viewport', () => {
  const w = loadShim(ALPHA).window;
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: 640 });
  Object.defineProperty(w, 'innerHeight', { configurable: true, value: 480 });
  assert.equal(w.outerWidth, 640);
  assert.equal(w.outerHeight, 480);
});

test('devicePixelRatio is pinned to the normalized value', () => {
  // Pixel density is a strong bit; the shim pins window.devicePixelRatio so
  // neither a direct read nor the resolution media queries below can recover it.
  const w = loadShim(ALPHA).window;
  assert.equal(w.devicePixelRatio, 1);
});

test('window position/outer/dpr overrides keep the native descriptor shape', () => {
  // Chromium/WebKit expose these as own, enumerable, configurable accessors on
  // the window; the shim must match so neither getOwnPropertyDescriptor nor a
  // getter.toString() probe can tell it apart.
  const w = loadShim(ALPHA).window;
  for (const p of ['screenX', 'outerWidth', 'devicePixelRatio']) {
    const d = Object.getOwnPropertyDescriptor(w, p);
    assert.equal(typeof (d && d.get), 'function', `${p} not an own accessor`);
    assert.equal(d.enumerable, true);
    assert.equal(d.configurable, true);
    assert.match(d.get.toString(), /\[native code\]/, `${p} getter not masked`);
  }
});

// --- letterbox mode (ETP-020) ---

test('letterbox mode mirrors screen.* to the real window.inner*', () => {
  // Flutter has physically sized the WebView, so window.inner* is truthful;
  // screen.* must report the same values (not the fixed 1920x1080).
  const dom = loadShim(ALPHA_LETTERBOX);
  const w = dom.window;
  assert.equal(w.screen.width, w.innerWidth);
  assert.equal(w.screen.height, w.innerHeight);
  assert.equal(w.screen.availWidth, w.innerWidth);
  assert.equal(w.screen.availHeight, w.innerHeight);
});

test('letterbox screen.* tracks a changed viewport (mirrors, not a snapshot)', () => {
  const dom = loadShim(ALPHA_LETTERBOX);
  // A rotation re-sizes the box; screen.* should follow window.inner*.
  Object.defineProperty(dom.window, 'innerWidth', { configurable: true, value: 800 });
  Object.defineProperty(dom.window, 'innerHeight', { configurable: true, value: 600 });
  assert.equal(dom.window.screen.width, 800);
  assert.equal(dom.window.screen.height, 600);
});

test('non-letterbox leaves window.inner* untouched (real values)', () => {
  // Without letterboxing the shim does not fake the window — only screen.*
  // is pinned (asserted above), and the real viewport stands.
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.innerWidth, 1024); // jsdom default, unmodified
});

// --- matchMedia device-dimension agreement ---

test('non-letterbox: (max/min-device-width) resolve against the pinned 1920', () => {
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(max-device-width: 1920px)').matches, true);
  assert.equal(mm('(max-device-width: 1919px)').matches, false);
  assert.equal(mm('(min-device-width: 1920px)').matches, true);
  assert.equal(mm('(min-device-width: 1921px)').matches, false);
  assert.equal(mm('(device-width: 1920px)').matches, true);
});

test('non-letterbox: device-height resolves against the pinned 1080', () => {
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(max-device-height: 1080px)').matches, true);
  assert.equal(mm('(min-device-height: 1081px)').matches, false);
  assert.equal(mm('(device-height: 1080px)').matches, true);
});

test('letterbox: device dims track window.inner* (agree with screen.*)', () => {
  const dom = loadShim(ALPHA_LETTERBOX);
  const w = dom.window;
  // screen.* mirrors window.inner* in letterbox mode; device-* media queries
  // must agree, or a binary search recovers the real screen.
  assert.equal(w.matchMedia(`(device-width: ${w.innerWidth}px)`).matches, true);
  assert.equal(w.matchMedia(`(device-height: ${w.innerHeight}px)`).matches, true);
  // A re-snap (rotation) changes window.inner*; the wrapper follows it.
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: 800 });
  assert.equal(w.matchMedia('(device-width: 800px)').matches, true);
  assert.equal(w.matchMedia('(device-width: 1024px)').matches, false);
});

test('matchMedia delegates non-device queries to the real implementation', () => {
  const dom = loadShim(ALPHA);
  // A width (viewport, not device) query is not intercepted — it reaches the
  // stub, which reports matches:false.
  const r = dom.window.matchMedia('(min-width: 100px)');
  assert.equal(r.matches, false);
  assert.equal(r.media, '(min-width: 100px)');
  const delegated = dom.window.__calls.filter(c => c.name === 'matchMedia');
  assert.ok(delegated.length >= 1, 'non-device query was not delegated');
});

test('compound, range and ratio device queries are rewritten, never delegated raw (SEC-019)', () => {
  const seen = [];
  const dom = loadShim(ALPHA, undefined, (w) => {
    // A stand-in engine that evaluates only the two sentinel features the
    // rewrite emits, joined by `and`.
    w.matchMedia = function matchMedia(q) {
      seen.push(q);
      return {
        matches: !/99999999px/.test(q), media: q, onchange: null,
        addListener() {}, removeListener() {},
        addEventListener() {}, removeEventListener() {},
        dispatchEvent() { return false; },
      };
    };
  });
  const mm = dom.window.matchMedia;
  assert.equal(mm('(max-device-width: 1920px) and (min-width: 0px)').matches, true);
  assert.equal(mm('(max-device-width: 1919px) and (min-width: 0px)').matches, false);
  assert.equal(mm('screen and (max-device-width: 1919px)').matches, false);
  assert.equal(mm('(device-width >= 1920px)').matches, true);
  assert.equal(mm('(device-width < 1920px)').matches, false);
  assert.equal(mm('(1000px <= device-width <= 2000px)').matches, true);
  assert.equal(mm('(1000px <= device-width < 1920px)').matches, false);
  assert.equal(mm('(device-aspect-ratio: 16/9)').matches, true);
  assert.equal(mm('(min-device-aspect-ratio: 2/1)').matches, false);
  assert.equal(mm('(max-device-width: 120em)').matches, true);
  assert.equal(mm('(max-device-height: 67.4em)').matches, false);
  const q = '(max-device-width: 1919px) and (min-width: 0px)';
  assert.equal(mm(q).media, q);
  for (const s of seen) {
    assert.doesNotMatch(s, /device-(width|height|aspect-ratio)/i,
      `a raw device query reached the engine: ${s}`);
  }
});

test('resolution media queries resolve against the pinned devicePixelRatio=1', () => {
  // A (min-resolution:) binary search must agree with window.devicePixelRatio,
  // or it recovers the real pixel density the property hid (a CreepJS CSS leak).
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(resolution: 1dppx)').matches, true);
  assert.equal(mm('(min-resolution: 1dppx)').matches, true);
  assert.equal(mm('(min-resolution: 2dppx)').matches, false);
  assert.equal(mm('(max-resolution: 1dppx)').matches, true);
  assert.equal(mm('(max-resolution: 0.9dppx)').matches, false);
  assert.equal(mm('(min-resolution: 1x)').matches, true);
  // Unit conversion: 96dpi == 1dppx, 192dpi == 2dppx.
  assert.equal(mm('(min-resolution: 96dpi)').matches, true);
  assert.equal(mm('(min-resolution: 192dpi)').matches, false);
  // Range syntax, single feature.
  assert.equal(mm('(0.5dppx <= resolution <= 2dppx)').matches, true);
  assert.equal(mm('(resolution >= 2dppx)').matches, false);
});

test('-webkit-device-pixel-ratio queries agree with the pin; bare form delegates', () => {
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(-webkit-min-device-pixel-ratio: 1)').matches, true);
  assert.equal(mm('(-webkit-min-device-pixel-ratio: 2)').matches, false);
  assert.equal(mm('(-webkit-max-device-pixel-ratio: 2)').matches, true);
  assert.equal(mm('(-webkit-device-pixel-ratio: 1)').matches, true);
  // Bare device-pixel-ratio (no -webkit-) is not a real feature in any engine;
  // the shim declines it so it delegates to the real impl rather than inventing
  // a value the engine would never report.
  const dom = loadShim(ALPHA);
  dom.window.__calls.length = 0;
  const r = dom.window.matchMedia('(min-device-pixel-ratio: 2)');
  assert.equal(r.matches, false);
  const delegated = dom.window.__calls.filter(c => c.name === 'matchMedia');
  assert.ok(delegated.length >= 1, 'bare device-pixel-ratio was not delegated');
});

test('pointer/hover media queries answer for the no-touch desktop posture', () => {
  // maxTouchPoints is pinned to 0; the input media queries must agree, or a
  // (pointer: coarse) / (hover: none) probe reveals the real touch device and
  // contradicts it.
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(pointer: fine)').matches, true);
  assert.equal(mm('(pointer: coarse)').matches, false);
  assert.equal(mm('(pointer: none)').matches, false);
  assert.equal(mm('(any-pointer: fine)').matches, true);
  assert.equal(mm('(any-pointer: coarse)').matches, false);
  assert.equal(mm('(hover: hover)').matches, true);
  assert.equal(mm('(hover: none)').matches, false);
  assert.equal(mm('(any-hover: hover)').matches, true);
  assert.equal(mm('(any-hover: none)').matches, false);
  // Boolean (valueless) form: a fine pointer exists and hover is possible.
  assert.equal(mm('(pointer)').matches, true);
  assert.equal(mm('(hover)').matches, true);
});

test('color-gamut answers for a generic sRGB display (ETP-010)', () => {
  // A wide-gamut (P3/rec2020) panel is a strong device signal and would
  // contradict the pinned 24-bit screen.colorDepth. The shim reports sRGB only.
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(color-gamut: srgb)').matches, true);
  assert.equal(mm('(color-gamut: p3)').matches, false);
  assert.equal(mm('(color-gamut: rec2020)').matches, false);
});

test('monochrome answers for a colour (non-monochrome) screen (ETP-010)', () => {
  const mm = loadShim(ALPHA).window.matchMedia;
  // Boolean form: a colour screen has monochrome depth 0, so (monochrome) is false.
  assert.equal(mm('(monochrome)').matches, false);
  assert.equal(mm('(monochrome: 0)').matches, true);
  assert.equal(mm('(min-monochrome: 1)').matches, false);
  assert.equal(mm('(max-monochrome: 0)').matches, true);
  assert.equal(mm('(max-monochrome: 8)').matches, true);
});

test('update answers for a fast-repainting display (ETP-010)', () => {
  const mm = loadShim(ALPHA).window.matchMedia;
  assert.equal(mm('(update: fast)').matches, true);
  assert.equal(mm('(update: slow)').matches, false);
  assert.equal(mm('(update: none)').matches, false);
  // Boolean form: a fast display is not 'none', so (update) is true.
  assert.equal(mm('(update)').matches, true);
});

test('display-feature queries are rewritten in compound form, never delegated raw', () => {
  const seen = [];
  const dom = loadShim(ALPHA, undefined, (w) => {
    w.matchMedia = function matchMedia(q) {
      seen.push(q);
      return {
        matches: !/99999999px/.test(q), media: q, onchange: null,
        addListener() {}, removeListener() {},
        addEventListener() {}, removeEventListener() {},
        dispatchEvent() { return false; },
      };
    };
  });
  const mm = dom.window.matchMedia;
  assert.equal(mm('(color-gamut: srgb) and (min-width: 0px)').matches, true);
  assert.equal(mm('(color-gamut: p3) and (min-width: 0px)').matches, false);
  assert.equal(mm('screen and (update: fast)').matches, true);
  assert.equal(mm('(monochrome) and (min-width: 0px)').matches, false);
  const q = '(color-gamut: p3) and (min-width: 0px)';
  assert.equal(mm(q).media, q);
  for (const s of seen) {
    assert.doesNotMatch(s, /color-gamut|monochrome|\bupdate\b/i,
      `a raw display query reached the engine: ${s}`);
  }
});

test('patched matchMedia stringifies as [native code]', () => {
  const dom = loadShim(ALPHA);
  const s = dom.window.Function.prototype.toString.call(dom.window.matchMedia);
  assert.match(s, /\[native code\]/);
});

// --- console.* (ETP-029) ---

// The console wrapper flutter_inappwebview installs at document start on iOS,
// macOS and Linux (ConsoleLogJS), before any user script, transcribed with
// its bridge call left out.
function pluginConsoleWrapper() {
  (function(console) {
    var oldLogs = {
      'consoleLog': console.log,
      'consoleDebug': console.debug,
      'consoleError': console.error,
      'consoleInfo': console.info,
      'consoleWarn': console.warn,
    };
    for (var k in oldLogs) {
      (function(oldLog) {
        var logLevel = oldLog.replace('console', '').toLowerCase();
        console[logLevel] = function() {
          oldLogs[oldLog].apply(null, arguments);
          globalThis.__bridged = (globalThis.__bridged || []).concat([logLevel]);
        };
      })(k);
    }
  })(globalThis.console);
}

test('ETP-029: the plugin\'s console wrappers stringify and name themselves as native', () => {
  const dom = loadShim(ALPHA, undefined, (w) => w.eval(scriptOf(pluginConsoleWrapper)));
  const w = dom.window;
  for (const k of ['log', 'debug', 'error', 'info', 'warn']) {
    const fn = w.console[k];
    assert.equal(w.Function.prototype.toString.call(fn), `function ${k}() { [native code] }`, k);
    assert.equal(fn.name, k);
  }
  w.console.info('still bridged');
  assert.deepEqual(Array.from(w.__bridged), ['info'], 'the wrapper no longer reaches the plugin');
});

test('ETP-029: without the plugin\'s wrappers the console is left as it was', () => {
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.console.log.name, 'log');
  assert.match(dom.window.Function.prototype.toString.call(dom.window.console.log), /\[native code\]|\{/);
});

// --- navigator.* ---

test('navigator.hardwareConcurrency is in the seeded range [4, 8]', () => {
  const dom = loadShim(ALPHA);
  const hc = dom.window.navigator.hardwareConcurrency;
  assert.equal(typeof hc, 'number');
  assert.ok(hc >= 4 && hc <= 8, `hardwareConcurrency=${hc} out of range`);
});

test('navigator.deviceMemory is one of {4, 8}', () => {
  const dom = loadShim(ALPHA, undefined, seedChromiumNav);
  const dm = dom.window.navigator.deviceMemory;
  assert.ok(dm === 4 || dm === 8, `deviceMemory=${dm} not in {4,8}`);
});

test('same seed → same hardwareConcurrency / deviceMemory across runs', () => {
  // Per-site stability: a given site must report the same hardware
  // fingerprint on every launch. Re-loading the same fixture twice
  // must produce the same numbers.
  const a = loadShim(ALPHA, undefined, seedChromiumNav);
  const b = loadShim(ALPHA, undefined, seedChromiumNav);
  assert.equal(a.window.navigator.hardwareConcurrency,
    b.window.navigator.hardwareConcurrency);
  assert.equal(a.window.navigator.deviceMemory,
    b.window.navigator.deviceMemory);
});

test('different seeds may report different deviceMemory', () => {
  // Cross-site uniqueness: two different seeds should at least sometimes
  // disagree. Since deviceMemory is binary {4, 8} we check the values
  // are present and well-formed; the alpha/beta seeds were chosen to
  // straddle the threshold.
  const a = loadShim(ALPHA, undefined, seedChromiumNav).window.navigator.deviceMemory;
  const b = loadShim(BETA, undefined, seedChromiumNav).window.navigator.deviceMemory;
  assert.ok([4, 8].includes(a));
  assert.ok([4, 8].includes(b));
});

test('performance.memory reports a generic desktop heap (ETP-010)', () => {
  const w = loadShim(ALPHA, undefined, seedChromiumPerf).window;
  const m = w.performance.memory;
  assert.equal(m.jsHeapSizeLimit, 2172649472);
  assert.equal(m.totalJSHeapSize, 10000000);
  assert.equal(m.usedJSHeapSize, 10000000);
  assert.ok(m.usedJSHeapSize <= m.totalJSHeapSize);
  assert.ok(m.totalJSHeapSize <= m.jsHeapSizeLimit);
});

test('performance.memory keeps the engine shape: fresh object, inherited fields', () => {
  const w = loadShim(ALPHA, undefined, seedChromiumPerf).window;
  // Chromium returns a fresh object per read whose fields are getters on the
  // object's prototype, not own properties; the shim must match both, or a page
  // tells it apart by identity or by shape.
  assert.notEqual(w.performance.memory, w.performance.memory);
  const m = w.performance.memory;
  assert.deepEqual(Object.keys(m), []);
  assert.equal(Object.prototype.hasOwnProperty.call(m, 'jsHeapSizeLimit'), false);
  const d = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(m), 'jsHeapSizeLimit');
  assert.ok(d && typeof d.get === 'function' && d.enumerable && d.configurable,
    'jsHeapSizeLimit is not an enumerable, configurable getter on the prototype');
});

test('performance.memory is NOT introduced where the engine lacks it', () => {
  // No seed: jsdom's performance has no .memory, like WebKit. The shim must not
  // add it (a one-expression `'memory' in performance` tell).
  const w = loadShim(ALPHA).window;
  assert.equal('memory' in w.performance, false);
});

test('storage.estimate pins quota and passes usage through (ETP-010)', async () => {
  const w = loadShim(ALPHA, undefined, seedChromiumStorage).window;
  const est = await w.navigator.storage.estimate();
  assert.equal(est.quota, 10737418240);
  assert.equal(est.usage, 4242);
  assert.deepEqual(est.usageDetails, { indexedDB: 4242 });
  assert.ok(est.quota >= est.usage);
});

test('storage.estimate quota never drops below the real usage', async () => {
  const w = loadShim(ALPHA, undefined, (win) =>
    seedChromiumStorage(win, { quota: 99999999999999, usage: 20000000000 })).window;
  const est = await w.navigator.storage.estimate();
  // Real usage (20 GB) exceeds the 10 GiB floor, so quota tracks it rather than
  // reporting a quota below usage (a contradiction a real engine never shows).
  assert.equal(est.quota, 20000000000);
  assert.equal(est.usage, 20000000000);
});

test('storage.estimate is NOT introduced where the engine lacks StorageManager', () => {
  // No seed: jsdom has no StorageManager, like a non-secure context. The shim
  // must not invent navigator.storage.
  const w = loadShim(ALPHA).window;
  assert.equal('StorageManager' in w, false);
});

test('patched storage.estimate stringifies as [native code]', () => {
  const w = loadShim(ALPHA, undefined, seedChromiumStorage).window;
  const s = w.Function.prototype.toString.call(w.StorageManager.prototype.estimate);
  assert.match(s, /\[native code\]/);
});

test('navigator.plugins is empty PluginArray-shaped', () => {
  const dom = loadShim(ALPHA);
  const plugins = dom.window.navigator.plugins;
  assert.equal(plugins.length, 0);
  assert.equal(typeof plugins.item, 'function');
  assert.equal(plugins.item(0), null);
  assert.equal(typeof plugins.namedItem, 'function');
  assert.equal(typeof plugins.refresh, 'function');
});

test('navigator.mimeTypes is empty', () => {
  const dom = loadShim(ALPHA);
  const mt = dom.window.navigator.mimeTypes;
  assert.equal(mt.length, 0);
  assert.equal(mt.item(0), null);
});

test('a populated plugin list is actually emptied', () => {
  const dom = loadShim(ALPHA, undefined, seedPlugins);
  const plugins = dom.window.navigator.plugins;
  assert.equal(plugins.length, 0);
  assert.equal(plugins.item(0), null);
  assert.equal(plugins.namedItem('PDF Viewer'), null);
  assert.equal(dom.window.navigator.mimeTypes.length, 0);
});

test('the emptied collections are not arrays and carry no own properties', () => {
  const dom = loadShim(ALPHA, undefined, seedPlugins);
  for (const c of [dom.window.navigator.plugins, dom.window.navigator.mimeTypes]) {
    assert.equal(Array.isArray(c), false);
    assert.deepEqual(Object.getOwnPropertyNames(c), []);
  }
});

test('navigator.getBattery resolves to fixed values (ETP-011)', async () => {
  const dom = loadShim(ALPHA, undefined, seedChromiumNav);
  const battery = await dom.window.navigator.getBattery();
  assert.equal(battery.charging, true);
  assert.equal(battery.level, 1);
  assert.equal(battery.dischargingTime, Infinity);
  assert.equal(typeof battery.addEventListener, 'function');
});

test('the shim introduces no navigator property the engine lacks', () => {
  // Class-level gate for ETP-010. An absent property that appears under the
  // shim answers `'x' in navigator` differently from the real engine, which
  // is the same leak as an own-property override and needs no measurement.
  const dom = makeDom();
  const before = navKeys(dom.window.navigator);
  dom.window.eval(ALPHA);
  const added = [...navKeys(dom.window.navigator)].filter((k) => !before.has(k));
  assert.deepEqual(added, [], `shim added ${added.join(', ')} to navigator`);
});

test('deviceMemory stays absent on an engine without it', () => {
  // Chromium-only, so on the WebKit builds behind iOS, macOS and Linux the
  // spoofed value must not appear at all.
  const dom = loadShim(ALPHA);
  assert.equal('deviceMemory' in dom.window.navigator, false);
  assert.equal(dom.window.navigator.deviceMemory, undefined);
});

test('navigator.connection reports fixed link values (ETP-026)', () => {
  const dom = loadShim(ALPHA, undefined, seedConnection);
  const c = dom.window.navigator.connection;
  assert.equal(c.effectiveType, '4g');
  assert.equal(c.rtt, 50);
  assert.equal(c.downlink, 10);
  assert.equal(c.saveData, false);
});

test('navigator.connection gains no field the engine lacks (ETP-026)', () => {
  const dom = loadShim(ALPHA, undefined, seedConnection);
  const c = dom.window.navigator.connection;
  // Desktop Chromium has neither, and the seeded interface above has neither.
  assert.equal('type' in c, false);
  assert.equal('downlinkMax' in c, false);
});

test('a change listener on navigator.connection is not registered (ETP-026)', () => {
  // Static values plus a change event is a contradiction, and the event's
  // timing alone tracks the user moving between networks.
  const dom = loadShim(ALPHA, undefined, seedConnection);
  dom.window.navigator.connection.addEventListener('change', () => {});
  dom.window.navigator.connection.addEventListener('typechange', () => {});
  assert.deepEqual(dom.window.__connListeners, ['typechange']);
});

test('navigator.connection.onchange round-trips but never fires (ETP-026)', () => {
  // A handler slot that answers null after an assignment is itself a
  // one-expression tell. The value is kept, the engine never sees it.
  const dom = loadShim(ALPHA, undefined, seedConnection);
  const c = dom.window.navigator.connection;
  assert.equal(c.onchange, null);
  const fn = () => {};
  c.onchange = fn;
  assert.equal(c.onchange, fn);
  c.onchange = 42;
  assert.equal(c.onchange, null, 'a non-function assigns as null, as natively');
  // Nothing reached the engine: the seeded interface records registrations.
  assert.deepEqual(dom.window.__connListeners, []);
});

test('getBattery stays absent on an engine without it', () => {
  const dom = loadShim(ALPHA);
  assert.equal('getBattery' in dom.window.navigator, false);
  assert.equal(dom.window.navigator.getBattery, undefined);
});

test('speechSynthesis.getVoices returns []', () => {
  const dom = loadShim(ALPHA);
  // We patched SpeechSynthesis.prototype, so a fresh instance has the
  // override. Cross-realm: jsdom Array vs Node Array fails deepEqual
  // even when both are []; assert on length + element absence instead.
  const ss = new dom.window.SpeechSynthesis();
  const voices = ss.getVoices();
  assert.equal(voices.length, 0);
});

test('navigator overrides land on Navigator.prototype, not the instance', () => {
  const dom = loadShim(ALPHA);
  const own = Object.getOwnPropertyNames(dom.window.navigator);
  for (const leaked of ['hardwareConcurrency', 'deviceMemory', 'plugins',
                        'mimeTypes', 'getBattery']) {
    assert.equal(own.includes(leaked), false,
      `${leaked} leaks as own-property: ${JSON.stringify(own)}`);
  }
});

// --- Canvas 2D ---

test('OffscreenCanvasRenderingContext2D.getImageData is noised like the on-screen one (SEC-018)', () => {
  const read = (fixture) => {
    const dom = loadShim(fixture);
    const ctx = new dom.window.OffscreenCanvas(64, 64).getContext('2d');
    return Array.from(ctx.getImageData(0, 0, 64, 64).data);
  };
  const a = read(ALPHA);
  assert.ok(a.some((v, i) => i % 4 === 0 && v !== 100), 'no pixel was touched');
  assert.deepEqual(a, read(ALPHA), 'the noise must be stable per site');
  assert.notDeepEqual(a, read(BETA));
});

test('OffscreenCanvas.convertToBlob encodes a noised copy, never the canvas (SEC-018)', async () => {
  const dom = loadShim(ALPHA);
  const c = new dom.window.OffscreenCanvas(8, 8);
  c.getContext('2d');
  await c.convertToBlob();
  const calls = dom.window.__calls;
  assert.equal(calls.filter(x => x.name === 'osc.fillRect').length, 0);
  const encoded = calls.filter(x => x.name === 'osc.convertToBlob');
  assert.equal(encoded.length, 1);
  assert.notEqual(encoded[0].args[0], c, 'the encode read the page\'s canvas');
  assert.equal(calls.filter(x => x.name === 'osc.putImageData').length, 1);
  assert.match(
    dom.window.Function.prototype.toString.call(dom.window.OffscreenCanvas.prototype.convertToBlob),
    /\[native code\]/,
  );
});

test('CanvasRenderingContext2D.prototype.getImageData calls original and returns ImageData', () => {
  const dom = loadShim(ALPHA);
  const ctx = new dom.window.CanvasRenderingContext2D();
  const img = ctx.getImageData(0, 0, 4, 4);
  assert.equal(img.width, 4);
  assert.equal(img.height, 4);
  assert.equal(img.data.length, 64);
  // The original read the rectangle, then it with a border: the noise of
  // a pixel is its 3x3 block's.
  const calls = dom.window.__calls.filter(c => c.name === 'ctx.getImageData');
  assert.deepEqual(calls.map(c => c.args), [[0, 0, 4, 4], [-1, -1, 6, 6]]);
});

test('an encode paints nothing onto the page\'s canvas (ETP-005)', () => {
  // A painted pixel made the canvas change under the page's own reads and
  // two encodes of one canvas disagree.
  const dom = loadShim(ALPHA);
  const canvas = dom.window.document.createElement('canvas');
  canvas.width = 32; canvas.height = 32;
  canvas.getContext('2d');
  canvas.toDataURL('image/png');
  canvas.toDataURL('image/png');
  const calls = dom.window.__calls;
  assert.equal(calls.filter((c) => c.name === 'ctx.fillRect').length, 0);
  assert.ok(calls.filter((c) => c.name === 'ctx.putImageData')
    .every((c) => c.args[2] !== canvas.getContext('2d')),
  'the noised pixels were put onto the page\'s canvas');
});

test('a canvas pixel reads the same through any rectangle (ETP-005)', () => {
  const dom = loadShim(ALPHA);
  const ctx = new dom.window.CanvasRenderingContext2D();
  const whole = ctx.getImageData(0, 0, 16, 16).data;
  assert.ok(whole.some((v, i) => i % 4 === 0 && v !== ((i >> 2) % 16 * 31 + ((i >> 2) >> 4) * 17) % 251),
    'no pixel was noised');
  for (let y = 0; y < 16; y++) {
    for (let x = 0; x < 16; x++) {
      const one = ctx.getImageData(x, y, 1, 1).data;
      assert.deepEqual(Array.from(one),
        Array.from(whole.slice((y * 16 + x) * 4, (y * 16 + x) * 4 + 4)),
        `pixel ${x},${y} read alone disagrees with the whole read`);
    }
  }
});

test('performance.now is quantized without becoming an own property', () => {
  // A pristine engine reports no own properties on `performance`; assigning
  // the wrapper to the instance announced the quantization through the one
  // enumeration the rest of the shim stays out of.
  const dom = loadShim(ALPHA);
  assert.deepEqual(Object.getOwnPropertyNames(dom.window.performance), []);
  const t = dom.window.performance.now();
  assert.equal(t % 5, 0);
});

test('Canvas toDataURL invokes the original on a noised copy (ETP-005)', () => {
  const dom = loadShim(ALPHA);
  const canvas = dom.window.document.createElement('canvas');
  canvas.width = 8;
  canvas.height = 8;
  canvas.getContext('2d');
  const url = canvas.toDataURL('image/png');
  assert.match(url, /^data:image\/png;base64,STUB$/);
  const tdu = dom.window.__calls.filter(c => c.name === 'canvas.toDataURL');
  assert.equal(tdu.length, 1, 'original toDataURL was not invoked');
  assert.notEqual(tdu[0].args[1], canvas, 'the encode read the page\'s canvas');
  assert.equal(tdu[0].args[0], 'image/png');
});

test('a canvas with no context is encoded as it is, and given none (ETP-005)', () => {
  // Making a 2D context to read it would leave a canvas the page meant
  // for WebGL unable to get one.
  const dom = loadShim(ALPHA);
  const canvas = dom.window.document.createElement('canvas');
  canvas.toDataURL();
  const calls = dom.window.__calls;
  assert.equal(calls.filter(c => c.name === 'canvas.getContext').length, 0);
  assert.equal(calls.find(c => c.name === 'canvas.toDataURL').args[1], canvas);
});

test('measureText returns jittered numeric fields and preserves shape (ETP-008)', () => {
  const dom = loadShim(ALPHA);
  const ctx = new dom.window.CanvasRenderingContext2D();
  const m = ctx.measureText('hello');
  // Width should be very close to but not equal the raw 42 (multiplicative
  // ±0.01% jitter).
  assert.notEqual(m.width, 42);
  assert.ok(Math.abs(m.width - 42) < 42 * 0.001,
    `width=${m.width} jitter outside ±0.1% bound`);
  // Other numeric fields are jittered too; non-numeric fields untouched.
  assert.equal(typeof m.actualBoundingBoxAscent, 'number');
});

test('measureText hands back the engine TextMetrics, not a copy', () => {
  // The old wrapper returned a plain object: `instanceof TextMetrics` false,
  // prototype chain ending at Object, and zero own properties turned into
  // five. All three are readable in one line.
  const dom = loadShim(ALPHA);
  const m = new dom.window.CanvasRenderingContext2D().measureText('hello');
  assert.ok(m instanceof dom.window.TextMetrics);
  assert.equal(Object.getPrototypeOf(m), dom.window.TextMetrics.prototype);
  assert.deepEqual(Object.getOwnPropertyNames(m).filter((k) => k !== '_v'), []);
});

test('measureText jitter is deterministic per seed + text', () => {
  // Same site, same text → same width across reads. A varying jitter
  // would let a fingerprinter average it away.
  const dom1 = loadShim(ALPHA);
  const dom2 = loadShim(ALPHA);
  const m1 = new dom1.window.CanvasRenderingContext2D().measureText('hello');
  const m2 = new dom2.window.CanvasRenderingContext2D().measureText('hello');
  assert.equal(m1.width, m2.width);
});

test('measureText jitter differs per seed (cross-site uniqueness)', () => {
  const a = new (loadShim(ALPHA).window.CanvasRenderingContext2D)().measureText('hello');
  const b = new (loadShim(BETA).window.CanvasRenderingContext2D)().measureText('hello');
  assert.notEqual(a.width, b.width);
});

// --- WebGL ---

test('WebGL.getParameter masks UNMASKED_VENDOR_WEBGL / UNMASKED_RENDERER_WEBGL (ETP-006)', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  // 37445 = UNMASKED_VENDOR_WEBGL, 37446 = UNMASKED_RENDERER_WEBGL.
  // The stub would have returned STUB-VENDOR / STUB-RENDERER; the shim
  // must rewrite to the constant generic identifier.
  assert.equal(gl.getParameter(37445), 'WebSpace');
  assert.equal(gl.getParameter(37446), 'WebSpace WebGL');
});

test('WebGL.getParameter masks GL_VENDOR / GL_RENDERER', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  assert.equal(gl.getParameter(7936), 'WebSpace');
  assert.equal(gl.getParameter(7937), 'WebSpace WebGL');
});

test('WebGL.getParameter falls through for non-vendor params', () => {
  // A pname the shim does not intercept must reach the underlying impl.
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  // 1 is not a vendor/renderer pname; stub returns null.
  assert.equal(gl.getParameter(1), null);
  const calls = dom.window.__calls.filter(c => c.name === 'webgl.getParameter');
  assert.equal(calls.length, 1, 'underlying getParameter should have been called once');
});

test('WebGL.getShaderPrecisionFormat normalizes every precision to a desktop GPU (ETP-006)', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  const F = gl.FRAGMENT_SHADER;
  // Floats: highp and (GPU-leaking) mediump/lowp all report the highp profile,
  // so the reduced mediump ranges the stub returned (15/15/10) are masked.
  for (const p of [gl.HIGH_FLOAT, gl.MEDIUM_FLOAT, gl.LOW_FLOAT]) {
    const r = gl.getShaderPrecisionFormat(F, p);
    assert.equal(r.rangeMin, 127);
    assert.equal(r.rangeMax, 127);
    assert.equal(r.precision, 23);
  }
  // Ints: the generic desktop 31/30/0, every precision the same.
  for (const p of [gl.HIGH_INT, gl.MEDIUM_INT, gl.LOW_INT]) {
    const r = gl.getShaderPrecisionFormat(F, p);
    assert.equal(r.rangeMin, 31);
    assert.equal(r.rangeMax, 30);
    assert.equal(r.precision, 0);
  }
});

test('WebGL.getShaderPrecisionFormat keeps the WebGLShaderPrecisionFormat type', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  const r = gl.getShaderPrecisionFormat(gl.FRAGMENT_SHADER, gl.HIGH_FLOAT);
  assert.ok(r instanceof dom.window.WebGLShaderPrecisionFormat,
    'result must still be a WebGLShaderPrecisionFormat so a page that checks the type is not tipped off');
});

test('WebGL.getSupportedExtensions returns the constant minimal list', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  // [...exts] copies into the Node realm so deepEqual works.
  const exts = [...gl.getSupportedExtensions()].sort();
  assert.deepEqual(exts, [
    'OES_element_index_uint',
    'OES_texture_float',
    'WEBGL_depth_texture',
  ]);
  // Vendor-leaking extensions are scrubbed.
  assert.equal(exts.includes('STUB_EXT_VENDOR_LEAK'), false);
});

test('WebGL.getSupportedExtensions returns an independent array per call', () => {
  // Returning the same frozen reference would let a script mutate the
  // shared state; returning a slice keeps every caller isolated.
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  const a = gl.getSupportedExtensions();
  const b = gl.getSupportedExtensions();
  assert.notEqual(a, b);
  assert.deepEqual([...a].sort(), [...b].sort());
});

test('WebGL.readPixels is noised alike through any rectangle (ETP-006)', () => {
  const dom = loadShim(ALPHA);
  const gl = new dom.window.WebGLRenderingContext();
  const raw = (x, y) => [0, 1, 2].map((k) => (x * 31 + y * 17 + k * 7) % 251);
  const whole = new dom.window.Uint8Array(16 * 16 * 4);
  gl.readPixels(0, 0, 16, 16, gl.RGBA, gl.UNSIGNED_BYTE, whole);
  let moved = 0;
  for (let y = 0; y < 16; y++) {
    for (let x = 0; x < 16; x++) {
      const at = (y * 16 + x) * 4;
      if (whole[at] !== raw(x, y)[0]) moved++;
      const one = new dom.window.Uint8Array(4);
      gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, one);
      assert.deepEqual(Array.from(one), Array.from(whole.slice(at, at + 4)),
        `pixel ${x},${y} read alone disagrees with the whole read`);
    }
  }
  assert.ok(moved > 0, 'no pixel was noised');
  // A read in another format is the engine's own.
  const floats = new dom.window.Uint8Array(4);
  gl.readPixels(3, 3, 1, 1, 0, 0, floats);
  assert.deepEqual(Array.from(floats), [...raw(3, 3), 255]);
});

test('WebGL2 inherits the same patches as WebGL1', () => {
  const dom = loadShim(ALPHA);
  // WebGL2RenderingContext.prototype is a child of WebGLRenderingContext.prototype
  // in our stub setup, so the wrapped methods are reachable on instances.
  const gl2 = new dom.window.WebGL2RenderingContext();
  assert.equal(gl2.getParameter(37445), 'WebSpace');
  assert.equal(gl2.getParameter(37446), 'WebSpace WebGL');
});

// --- Audio ---

test('AudioBuffer.getChannelData applies per-sample noise (ETP-007)', () => {
  const dom = loadShim(ALPHA);
  const buf = new dom.window.AudioBuffer();
  const data = buf.getChannelData(0);
  // Stub returns Float32Array of 0.5; noise magnitude is 1e-7. Every
  // sample should still be ≈0.5 but not exactly equal.
  let mutated = 0;
  for (const v of data) {
    if (Math.abs(v - 0.5) > 0 && Math.abs(v - 0.5) < 1e-6) mutated++;
  }
  assert.ok(mutated > 0, 'no samples mutated by audio noise pass');
});

test('AnalyserNode.getFloatFrequencyData applies dB-scale noise', () => {
  const dom = loadShim(ALPHA);
  const an = new dom.window.AnalyserNode();
  const arr = new Float32Array(32);
  for (let i = 0; i < arr.length; i++) arr[i] = -100;
  an.getFloatFrequencyData(arr);
  // Stub fills with -100; shim noise magnitude is 1e-4 — values should be
  // ≈-100 but not exactly.
  let mutated = 0;
  for (const v of arr) {
    if (v !== -100 && Math.abs(v + 100) < 1e-3) mutated++;
  }
  assert.ok(mutated > 0, 'frequency data was not noised');
});

// --- Timing ---

// The engine's clock under the shim, set by the test: `clock.t` is what
// performance.now() and Date.now() would read unrounded.
function stubClocks(window, clock) {
  Object.getPrototypeOf(window.performance).now = function now() { return clock.t; };
  window.Date.now = function now() { return 1700000000000 + clock.t; };
}

// Where each of the first `steps` 5 ms steps rounds up, offset into its step.
function roundingPoints(source, steps) {
  const clock = { t: 0 };
  const dom = loadShim(source, undefined, (w) => stubClocks(w, clock));
  const points = [];
  for (let step = 0; step < steps; step++) {
    let t = step * 5;
    clock.t = t;
    while (dom.window.performance.now() === step * 5) clock.t = (t += 0.01);
    points.push(Math.round((t - step * 5) * 100) / 100);
  }
  return points;
}

test('performance.now reads whole steps and never runs backwards', () => {
  const clock = { t: 0 };
  const dom = loadShim(ALPHA, undefined, (w) => stubClocks(w, clock));
  let last = -Infinity;
  for (let i = 0; i < 400; i++) {
    clock.t += 0.37;
    const t = dom.window.performance.now();
    assert.equal(t % 5, 0, `performance.now()=${t} is not a whole step`);
    assert.ok(t >= last, `performance.now() ran back from ${last} to ${t}`);
    assert.ok(Math.abs(t - clock.t) <= 5, `${t} is more than a step from ${clock.t}`);
    last = t;
  }
});

test('Date.now, timeOrigin and event timestamps read whole steps', () => {
  const dom = loadShim(ALPHA);
  assert.equal(dom.window.Date.now() % 5, 0);
  assert.equal(dom.window.performance.timeOrigin % 5, 0);
  assert.equal(new dom.window.Event('x').timeStamp % 5, 0);
});

test('where a step rounds up is drawn from the seed', () => {
  const alpha = roundingPoints(ALPHA, 12);
  for (const p of alpha) assert.ok(p > 0 && p <= 5, `rounding point ${p} is outside its step`);
  assert.ok(new Set(alpha).size > 6, `rounding points barely move: ${alpha}`);
  assert.deepEqual(roundingPoints(ALPHA, 12), alpha, 'one seed rounds at the same points');
  assert.notDeepEqual(roundingPoints(BETA, 12), alpha, 'another seed rounds at other points');
});

// --- ClientRects ---

test('Element.getBoundingClientRect returns a rect with sub-pixel jitter (ETP-013)', () => {
  const dom = loadShim(ALPHA);
  const div = dom.window.document.createElement('div');
  dom.window.document.body.appendChild(div);
  const r = div.getBoundingClientRect();
  // jsdom lays nothing out, so the raw rect is all zeros: whatever x and y
  // hold is the jitter.
  for (const key of ['x', 'y', 'left', 'top', 'right', 'bottom']) {
    assert.notEqual(r[key], 0, `${key} is the raw value`);
    assert.ok(Math.abs(r[key]) < 0.001, `${key}=${r[key]} outside the jitter`);
  }
  assert.equal(r.width, 0, 'width is not jittered');
  assert.equal(r.height, 0, 'height is not jittered');
  assert.equal(JSON.stringify(r), JSON.stringify(r.toJSON()));
  assert.equal(r.toJSON().x, r.x);
});

test('Range.getBoundingClientRect carries the jitter too (ETP-013)', () => {
  // jsdom has no layout for a Range; the engine's zero rect stands in for it.
  const dom = loadShim(ALPHA, undefined, (w) => {
    w.Range.prototype.getBoundingClientRect = function getBoundingClientRect() {
      return new w.DOMRect(0, 0, 0, 0);
    };
  });
  const range = dom.window.document.createRange();
  const r = range.getBoundingClientRect();
  assert.notEqual(r.x, 0, 'a Range rect is the raw value');
  assert.ok(Math.abs(r.x) < 0.001, `x=${r.x} outside the jitter`);
});

test('getBoundingClientRect returns a real DOMRect', () => {
  // Same class of tell as TextMetrics: the object literal this used to build
  // failed `instanceof DOMRect` and broke callers that type-checked it.
  const dom = loadShim(ALPHA);
  const el = dom.window.document.createElement('div');
  assert.ok(el.getBoundingClientRect() instanceof dom.window.DOMRect);
});

test('getClientRects is jittered too, and agrees with the bounding rect', () => {
  // Unwrapped, getClientRects handed back exact geometry for the same element
  // whose bounding rect was jittered: a bypass, and a disagreement between two
  // APIs that must agree.
  const dom = loadShim(ALPHA);
  const el = dom.window.document.createElement('div');
  const rects = el.getClientRects();
  assert.equal(rects.length, 2);
  for (const r of rects) {
    assert.ok(r instanceof dom.window.DOMRect);
  }
  assert.notEqual(rects[0].x, 10, 'first rect x must not be the raw value');
  assert.ok(Math.abs(rects[0].x - 10) < 0.001);
  assert.equal(rects[0].width, 30, 'width is not jittered');
  assert.equal(typeof rects.item, 'function');
  assert.equal(rects.item(0), rects[0]);
  assert.equal(rects.item(5), null);
});

test('getClientRects jitter is deterministic per seed and differs per seed', () => {
  const at = (fx) => loadShim(fx).window.document.createElement('div')
      .getClientRects()[0].x;
  assert.equal(at(ALPHA), at(ALPHA));
  assert.notEqual(at(ALPHA), at(BETA));
});

test('getBoundingClientRect is deterministic per (seed, element identity)', () => {
  const dom = loadShim(ALPHA);
  const div = dom.window.document.createElement('div');
  dom.window.document.body.appendChild(div);
  const a = div.getBoundingClientRect();
  const b = div.getBoundingClientRect();
  assert.equal(a.x, b.x);
  assert.equal(a.y, b.y);
});

// --- document.fonts.check ---

test('document.fonts.check answers true only for common platform fonts (ETP-009)', () => {
  const dom = loadShim(ALPHA);
  // Common families: should answer true.
  assert.equal(dom.window.document.fonts.check('12px Arial'), true);
  assert.equal(dom.window.document.fonts.check('12px "Times New Roman"'), true);
  assert.equal(dom.window.document.fonts.check('12px sans-serif'), true);
  assert.equal(dom.window.document.fonts.check('bold italic 14pt Helvetica'), true);
  // Made-up family should answer false even though the underlying stub
  // would have answered true (revealing the override is intentional —
  // the goal is to suppress the high-entropy installed-fonts axis).
  assert.equal(dom.window.document.fonts.check('12px UnobtainableFont'), false);
});

// --- Function.prototype.toString hardening ---

test('wrapped methods stringify as [native code] (ETP-014)', () => {
  // Detection by toString-probing is the most common way a fingerprint
  // script verifies an API is genuine. asNative(...) keys the function
  // into __wsFnStubs so toString returns the native stub. Must call the
  // PATCHED toString from the jsdom realm — Node's own
  // Function.prototype.toString hasn't been patched (different realm).
  const dom = loadShim(ALPHA);
  const ctx = new dom.window.CanvasRenderingContext2D();
  const s = dom.window.Function.prototype.toString.call(ctx.getImageData);
  assert.match(s, /\[native code\]/);
});

test('Function.prototype.toString itself stringifies as native', () => {
  // A naive patch where the patched toString returns its own source
  // would self-incriminate — fingerprinters call
  // Function.prototype.toString.call(Function.prototype.toString).
  const dom = loadShim(ALPHA);
  const fnToString = dom.window.Function.prototype.toString;
  const s = fnToString.call(fnToString);
  assert.match(s, /\[native code\]/);
});

// --- Re-entrance guard ---

test('re-running the shim does not double-wrap (idempotent) (ETP-015)', () => {
  // Both Android System WebView and WKWebView re-execute initialUserScripts
  // on every frame. The guard `__ws_anti_fp_shim__` must short-circuit
  // the second run so wrappers don't wrap themselves.
  const dom = makeDom();
  dom.window.eval(ALPHA);
  const beforeWidth = new dom.window.CanvasRenderingContext2D().measureText('x').width;
  dom.window.eval(ALPHA);  // re-run
  const afterWidth = new dom.window.CanvasRenderingContext2D().measureText('x').width;
  // If re-running double-wrapped, the jitter would compound. Re-entrance
  // guard makes the second run a no-op so the width is identical.
  assert.equal(beforeWidth, afterWidth);
});

// --- Smoke: shim loads cleanly under jsdom ---

test('shim does not throw under jsdom', () => {
  assert.doesNotThrow(() => loadShim(ALPHA));
  assert.doesNotThrow(() => loadShim(BETA));
});

// Answers the `display-mode` feature of a matchMedia query as an installed
// web app's (PWA-001): `standalone` matches, `browser`, `minimal-ui`,
// `fullscreen` and any other value do not. Sites read it to drop their
// "install our app" prompts and take their app layout.
//
// Only that feature is ours: each `(display-mode: X)` becomes `(grid: 0)`
// (always true on a bitmap screen) or `(grid: 1)` (always false), the same
// stand-ins the theme shim uses, and the matchMedia this script found
// evaluates the rest of the query. Whichever of the two runs first, the
// other wraps it, so both features are answered.
//
// The list keeps the query the page asked as its `media`. CSS
// `@media (display-mode: ...)` rules are the engine's, which no script
// reaches.
(function() {
  // @include _native_fn.js

  if (typeof window.matchMedia !== 'function') return;
  var inner = window.matchMedia;
  var FEATURE = /\(\s*display-mode\s*:\s*([a-z-]+)\s*\)/gi;
  var hasFeature = function(query) {
    FEATURE.lastIndex = 0;
    return FEATURE.test(query);
  };
  var rewrite = function(query) {
    return query.replace(FEATURE, function(feature, value) {
      return value.toLowerCase() === 'standalone' ? '(grid: 0)' : '(grid: 1)';
    });
  };
  var standInsHold = inner.call(window, '(grid: 0)').matches &&
    !inner.call(window, '(grid: 1)').matches;
  var _patchedMM = function matchMedia(query) {
    var text = String(query);
    if (!hasFeature(text)) return inner.apply(window, arguments);
    if (!standInsHold) {
      return { matches: /standalone/i.test(text), media: text, onchange: null,
        addEventListener: function() {}, removeEventListener: function() {},
        addListener: function() {}, removeListener: function() {} };
    }
    var list = inner.call(window, rewrite(text));
    if (typeof Proxy !== 'function') return list;
    return new Proxy(list, {
      get: function(target, key) {
        if (key === 'media') return text;
        var value = Reflect.get(target, key, target);
        return typeof value === 'function' ? value.bind(target) : value;
      },
      set: function(target, key, value) {
        return Reflect.set(target, key, value, target);
      }
    });
  };
  asNative(_patchedMM, 'matchMedia');
  window.matchMedia = _patchedMM;
})();

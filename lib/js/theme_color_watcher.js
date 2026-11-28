// Reports the colour the top document asks the browser's bars to take
// (PWA-002): the first `<meta name="theme-color">` whose `media` matches and
// whose content is a colour, as a browser picks it. Sent to CONFIG.handler
// once the document is parsed, and again each time the page changes it (a
// single-page app moving between sections), as a string: the colour as the
// engine reads it, or '' when the page asks for none.
//
// `media` goes through the page's matchMedia, so a theme-color for
// `(prefers-color-scheme: dark)` follows the scheme the app tells the page.
//
// Main frame only: a frame's colour is not its page's.
(function() {
  try {
    if (window !== window.top) return;
    var canvas = null;
    // A 2D context reads any CSS colour as `#rrggbb` or `rgba(...)`. One it
    // cannot read leaves the fill as it was, so two fills that differ before
    // it name an invalid colour.
    function readColor(value) {
      if (canvas === null) {
        try { canvas = document.createElement('canvas').getContext('2d') || false; } catch (e) { canvas = false; }
      }
      if (!canvas) return value.slice(0, 64);
      canvas.fillStyle = '#000000';
      canvas.fillStyle = value;
      var first = canvas.fillStyle;
      canvas.fillStyle = '#ffffff';
      canvas.fillStyle = value;
      return canvas.fillStyle === first ? String(first) : '';
    }
    function current() {
      var metas = document.querySelectorAll('meta[name]');
      for (var i = 0; i < metas.length; i++) {
        var el = metas[i];
        if ((el.getAttribute('name') || '').trim().toLowerCase() !== 'theme-color') continue;
        var media = el.getAttribute('media');
        if (media && typeof window.matchMedia === 'function' &&
            !window.matchMedia(media).matches) {
          continue;
        }
        var content = (el.getAttribute('content') || '').trim();
        if (!content) continue;
        var color = readColor(content);
        if (color) return color;
      }
      return '';
    }
    var reported = null;
    function report() {
      var color = current();
      if (color === reported) return;
      var iaw = window.flutter_inappwebview;
      if (!iaw || typeof iaw.callHandler !== 'function') return;
      reported = color;
      iaw.callHandler(CONFIG.handler, color);
    }
    var pending = false;
    function soon() {
      if (pending) return;
      pending = true;
      setTimeout(function() { pending = false; report(); }, 0);
    }
    function watch() {
      report();
      var root = document.documentElement;
      if (!root || typeof MutationObserver !== 'function') return;
      new MutationObserver(function(records) {
        for (var i = 0; i < records.length; i++) {
          var r = records[i];
          if (r.type === 'attributes' || isMeta(r.addedNodes) || isMeta(r.removedNodes)) {
            soon();
            return;
          }
        }
      }).observe(root, {
        childList: true,
        subtree: true,
        attributes: true,
        attributeFilter: ['content', 'name', 'media']
      });
    }
    function isMeta(nodes) {
      for (var i = 0; i < nodes.length; i++) {
        var n = nodes[i];
        if (n.nodeName === 'META' || (n.querySelector && n.querySelector('meta'))) return true;
      }
      return false;
    }
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', watch, { once: true });
    } else {
      watch();
    }
  } catch (e) {}
})();

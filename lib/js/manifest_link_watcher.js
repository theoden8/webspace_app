// Reports the web app manifest the top document links (PWA-005): the first
// `<link rel="manifest">` with an href, resolved by the page, to
// CONFIG.handler, once the document is parsed. The app checks it is the
// site's and fetches it; nothing here touches the network.
//
// Main frame only: a frame's manifest is not its page's.
(function() {
  try {
    if (window !== window.top) return;
    function report() {
      var iaw = window.flutter_inappwebview;
      if (!iaw || typeof iaw.callHandler !== 'function') return;
      var links = document.querySelectorAll('link[rel][href]');
      for (var i = 0; i < links.length; i++) {
        var rel = (links[i].getAttribute('rel') || '').toLowerCase().split(/\s+/);
        if (rel.indexOf('manifest') === -1) continue;
        iaw.callHandler(CONFIG.handler, String(links[i].href));
        return;
      }
    }
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', report, { once: true });
    } else {
      report();
    }
  } catch (e) {}
})();

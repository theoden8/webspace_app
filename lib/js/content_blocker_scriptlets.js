// The scriptlets a page's `+js(...)` rules run (CB-026), as adblock-rust
// assembled them from the downloaded uBO release: each a function, called in
// a try of its own. The code is spliced in at the @code line
// (PageJs.withCode), not passed as a value: a page's CSP refuses an eval.
//
// Once per document, and only on the host the code was assembled for: the
// DOCUMENT_START script and the onLoadStart copy can both reach a document,
// and a frame of another host has rules of its own.
(function () {
  if (location.hostname !== CONFIG.host) return;
  try {
    if (Object.prototype.hasOwnProperty.call(window, CONFIG.mark)) return;
    Object.defineProperty(window, CONFIG.mark, { value: true });
  } catch (e) {
    return;
  }
  // uBO's scriptlets read their options here; none are set.
  // eslint-disable-next-line no-unused-vars
  const scriptletGlobals = {};
  // @code
})();

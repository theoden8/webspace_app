// Find in page on WebKit, whose plugin find wraps every match in a span and
// posts one message per match, text inside <script> and <style> included: a
// single letter on a page with large inline scripts posts tens of thousands
// and the app is killed. This one reads the rendered text only, leaves the
// DOM as it is, stops at LIMIT matches and answers once, with the count.
var LIMIT = 1000;
var SKIP = 'script,style,noscript,template,textarea,select,head';
var ALL = 'webspace-find';
var ACTIVE = 'webspace-find-active';
var STYLE_ID = '__webspace_find_style__';

var state = window.__wsFind;
if (!state) {
  state = { ranges: [], active: 0 };
  Object.defineProperty(window, '__wsFind', { value: state });
}
var painted = !!(window.CSS && CSS.highlights && typeof Highlight === 'function');

function visible(el, seen) {
  if (seen.has(el)) return seen.get(el);
  var shown = !el.closest(SKIP) &&
    (typeof el.checkVisibility === 'function'
      ? el.checkVisibility({ visibilityProperty: true })
      : el.getClientRects().length > 0);
  seen.set(el, shown);
  return shown;
}

function collect(query) {
  var ranges = [];
  var root = document.body || document.documentElement;
  if (!root || !query) return ranges;
  var needle = query.toLowerCase();
  var folds = needle.length === query.length;
  var seen = new Map();
  var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (var node = walker.nextNode(); node && ranges.length < LIMIT; node = walker.nextNode()) {
    var text = node.nodeValue;
    if (!text || text.length < query.length) continue;
    var lower = text.toLowerCase();
    // A fold that changes the length moves every offset after it.
    var hay = folds && lower.length === text.length ? lower : text;
    var key = hay === lower ? needle : query;
    var at = hay.indexOf(key);
    if (at < 0 || !node.parentElement || !visible(node.parentElement, seen)) continue;
    while (at >= 0 && ranges.length < LIMIT) {
      var range = document.createRange();
      range.setStart(node, at);
      range.setEnd(node, at + key.length);
      ranges.push(range);
      at = hay.indexOf(key, at + key.length);
    }
  }
  return ranges;
}

function ensureStyle() {
  if (document.getElementById(STYLE_ID)) return;
  var style = document.createElement('style');
  style.id = STYLE_ID;
  style.textContent =
    '::highlight(' + ALL + '){background-color:#ffff00;color:#000;}' +
    '::highlight(' + ACTIVE + '){background-color:#ff9632;color:#000;}';
  (document.head || document.documentElement).appendChild(style);
}

function paint() {
  var current = state.ranges[state.active];
  if (painted) {
    if (state.ranges.length === 0) {
      CSS.highlights.delete(ALL);
      CSS.highlights.delete(ACTIVE);
      return;
    }
    ensureStyle();
    CSS.highlights.set(ALL, new Highlight(...state.ranges));
    CSS.highlights.set(ACTIVE, new Highlight(current));
  } else {
    var selection = window.getSelection();
    if (!selection) return;
    selection.removeAllRanges();
    if (current) selection.addRange(current);
  }
  var el = current && current.startContainer.parentElement;
  if (el) el.scrollIntoView({ block: 'center', inline: 'nearest' });
}

switch (CONFIG.op) {
  case 'search':
    state.ranges = collect(CONFIG.query);
    state.active = 0;
    break;
  case 'next':
    if (state.ranges.length > 0) {
      var n = state.ranges.length;
      state.active = (state.active + (CONFIG.forward ? 1 : -1) + n) % n;
    }
    break;
  case 'clear':
    state.ranges = [];
    state.active = 0;
    break;
}
paint();
return { active: state.active, total: state.ranges.length };

// Localization invariant L10N-002, ported from the former Dart
// test/l10n_no_hardcoded_text_test.dart so it runs in the Node checks job. A
// UI file must never pass a raw string literal into a user-facing display
// sink; every readable string goes through AppLocalizations.
//
// Our own widgets' display parameters take a `Localized`, which a literal
// is not, so the compiler holds them (rung 1). This gate is left with
// Flutter's own sinks, which take any String (rung 5: no type of ours
// reaches them), and with `Localized.verbatim`, the escape for data, which a
// literal would turn back into a way in for English.
//
// Every Dart file under the scanned roots is enforced, so a new screen is
// covered without an edit here. `exempt` named files not yet routed through
// AppLocalizations; it only shrank, and the migration it tracked is done, so
// it stays empty (L10N-005).

const test = require('node:test');
const assert = require('node:assert/strict');
const { read, exists, dartFiles, code, lineAt } = require('./helpers/source');

const exempt = new Set([]);

const scanned = ['lib/main.dart', 'lib/app.dart', ...dartFiles('lib/screens'), ...dartFiles('lib/widgets')];

// Display sinks that put a string directly on screen. A quoted literal
// opening immediately inside any of these is unkeyed text.
const sinkPatterns = [
  /\b(?:Text|SelectableText|Tooltip)\(\s*(?:const\s+)?['"]/g,
  /\b(?:tooltip|hintText|labelText|helperText|errorText|counterText|prefixText|suffixText|semanticLabel)\s*:\s*['"]/g,
  /\bLocalized\.verbatim\(\s*r?['"]/g,
];

function findHardcodedDisplayText(rel, source) {
  const stripped = code(source);
  const hits = [];
  for (const p of sinkPatterns) {
    for (const m of stripped.matchAll(p)) {
      const line = lineAt(stripped, m.index);
      const snippet = stripped.slice(m.index, m.index + 60).split('\n')[0].trim();
      hits.push(`  ${rel}:${line}: ${snippet}`);
    }
  }
  hits.sort();
  return hits;
}

test('L10N-005: the migration is complete, so nothing is exempt', () => {
  assert.deepEqual([...exempt], [], 'route the file through AppLocalizations instead of exempting it');
});

test('exempt files still exist', () => {
  assert.deepEqual([...exempt].filter((f) => !exists(f)), [],
    'Exempt file(s) no longer exist; drop them from `exempt`.');
});

test('UI files contain no hardcoded user-facing text', () => {
  const violations = scanned
    .filter((rel) => !exempt.has(rel))
    .flatMap((rel) => findHardcodedDisplayText(rel, read(rel)));
  assert.deepEqual(
    violations,
    [],
    `Hardcoded user-facing string(s) found. Route each through AppLocalizations:\n${violations.join('\n')}`,
  );
});

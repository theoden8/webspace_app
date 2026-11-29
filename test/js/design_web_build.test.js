// The design web targets build (DESIGN-002): `scripts/design_web.sh` compiles
// both entrypoints with the engine served locally and Roboto synced first.
//
// CI builds nothing for web, so the build itself runs before a push, as the
// formal checks do: `DESIGN_WEB=1 node --test test/js/design_web_build.test.js`.
// The script's shape is read on every PR (rung 5: a shell script is not a
// type), so a build that would fetch CanvasKit from gstatic.com or draw no
// text is caught without one.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { read } = require('./helpers/source');

const SCRIPT = 'scripts/design_web.sh';
const REPO = path.resolve(__dirname, '..', '..');
const TARGETS = {
  app: { entry: 'lib/design_app/main.dart', out: 'build/web' },
  gallery: { entry: 'lib/design_gallery/main.dart', out: 'build/design_gallery' },
};
const FACES = ['400Regular', '500Medium', '700Bold'];

/** What is wrong with the script's build of the two targets. */
function scriptProblems(script) {
  const problems = [];
  const code = script.replace(/^\s*#.*$/gm, '');
  if (!/^set -euo pipefail$/m.test(code)) {
    problems.push('a failing build does not fail the script');
  }
  for (const [name, { entry }] of Object.entries(TARGETS)) {
    if (!new RegExp(`^\\s*${name}\\)\\s+entry=${entry.replace(/\./g, '\\.')};`, 'm').test(code)) {
      problems.push(`${name} does not build ${entry}`);
    }
  }
  const build = code.search(/\$flutter build web /);
  const sync = code.indexOf('tool/design_gallery/sync_fonts.js');
  if (build === -1) problems.push('the script runs no web build');
  if (!/\$flutter build web [^\n]*--no-web-resources-cdn/.test(code)) {
    problems.push('the build fetches the engine from the CDN');
  }
  if (sync === -1 || sync > build) problems.push('Roboto is not synced before the build');
  return problems;
}

test('design_web.sh builds both entrypoints with the engine local and Roboto '
    + 'synced first (DESIGN-002)', () => {
  const script = read(SCRIPT);
  assert.deepEqual(scriptProblems(script), []);

  const cdn = script.replace(/(\$flutter build web [^\n]*) --no-web-resources-cdn/, '$1');
  assert.notEqual(cdn, script, 'the plant changed nothing');
  assert.deepEqual(scriptProblems(cdn), ['the build fetches the engine from the CDN']);

  const late = script.replace(/(node tool\/design_gallery\/sync_fonts\.js\n)([\s\S]*?\$flutter build web [^\n]*\n)/,
    '$2$1');
  assert.notEqual(late, script, 'the plant changed nothing');
  assert.deepEqual(scriptProblems(late), ['Roboto is not synced before the build']);
});

test('both design targets compile with a local engine and Roboto (DESIGN-002)', (t) => {
  if (process.env.DESIGN_WEB !== '1') {
    t.skip('builds for web; run with DESIGN_WEB=1 before a push');
    return;
  }
  for (const [name, { out }] of Object.entries(TARGETS)) {
    const run = spawnSync(path.join(REPO, SCRIPT), [name], {
      cwd: REPO,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    assert.equal(run.status, 0, `${name} did not build:\n${run.stdout}\n${run.stderr}`);
    const dir = path.join(REPO, out);
    assert.ok(fs.existsSync(path.join(dir, 'main.dart.js')), `${out} holds no compiled app`);
    assert.ok(fs.existsSync(path.join(dir, 'canvaskit', 'canvaskit.wasm')),
      `${out} does not serve CanvasKit itself`);
    const boot = fs.readFileSync(path.join(dir, 'flutter_bootstrap.js'), 'utf8');
    // The loader keeps gstatic.com as its fallback; the build config says
    // whether it is taken.
    assert.match(boot, /_flutter\.buildConfig = \{[^\n]*"useLocalCanvasKit":true/,
      `${out} loads the engine from gstatic.com`);
    for (const face of FACES) {
      assert.ok(fs.existsSync(path.join(dir, 'fonts', `Roboto_${face}.ttf`)),
        `${out} ships no Roboto ${face}`);
    }
  }
});

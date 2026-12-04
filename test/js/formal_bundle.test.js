// formal/bundle.sh carries exactly the memos a passing verify used to a
// machine with none, dated as it lands so the fortnight's sweep keeps them.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const script = path.resolve(__dirname, '../../formal/bundle.sh');
const MONTH = 30 * 86400;

/** A checkout with caches: `used` files were touched by the passing run,
 * `stale` ones before it began. */
function machine(t, { passed = true, passedBeforeStart = false } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'formal-bundle-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const root = path.join(dir, 'repo');
  const cache = path.join(dir, 'cache');
  const tlapm = path.join(dir, 'tlapm');
  const out = path.join(root, 'build/formal');
  fs.mkdirSync(path.join(root, 'formal'), { recursive: true });
  fs.copyFileSync(script, path.join(root, 'formal/bundle.sh'));
  // Twenty days back: a memo kept at its own date would be swept on landing.
  const now = Date.now() / 1000 - 20 * 86400;
  const write = (file, { at }) => {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, path.basename(file));
    fs.utimesSync(file, at, at);
  };
  write(path.join(out, '.started'), { at: now - 100 });
  if (passed) write(path.join(out, '.passed'), { at: passedBeforeStart ? now - 200 : now - 10 });
  write(path.join(cache, 'memo/used'), { at: now - 50 });
  write(path.join(cache, 'memo/stale'), { at: now - 300 });
  write(path.join(cache, 'replay/used'), { at: now - 50 });
  write(path.join(cache, 'replay/stale'), { at: now - 300 });
  write(path.join(cache, 'times/activation'), { at: now - 300 });
  write(path.join(tlapm, 'memo/used'), { at: now - 50 });
  write(path.join(tlapm, 'memo/stale'), { at: now - 300 });
  write(path.join(out, 'steps/0/.key'), { at: now - 300 });
  write(path.join(out, 'steps.0.log'), { at: now - 300 });
  return { root, cache, tlapm, out };
}

function run(m, ...args) {
  return spawnSync('bash', [path.join(m.root, 'formal/bundle.sh'), ...args], {
    encoding: 'utf8',
    env: { ...process.env, FORMAL_CACHE: m.cache, TLAPM_CACHE_DIR: m.tlapm },
  });
}

const files = (dir) => fs.existsSync(dir)
  ? fs.readdirSync(dir, { recursive: true })
    .filter((f) => fs.statSync(path.join(dir, f)).isFile()).sort()
  : [];

test('a bundle carries what the passing run used, dated as it lands', (t) => {
  const from = machine(t);
  const bundle = path.join(path.dirname(from.root), 'formal.tgz');
  const out = run(from, 'export', bundle);
  assert.equal(out.status, 0, out.stdout + out.stderr);

  const to = machine(t, { passed: false });
  for (const d of [to.cache, to.tlapm, path.join(to.out, 'steps'), path.join(to.out, 'steps.0.log')]) {
    fs.rmSync(d, { recursive: true });
  }
  const back = run(to, 'import', bundle);
  assert.equal(back.status, 0, back.stdout + back.stderr);
  assert.deepEqual(files(to.cache), ['memo/used', 'replay/used', 'times/activation']);
  assert.deepEqual(files(to.tlapm), ['memo/used']);
  assert.deepEqual(files(path.join(to.out, 'steps')), ['0/.key']);
  assert.ok(fs.existsSync(path.join(to.out, 'steps.0.log')), 'a kept shard needs its log');
  const age = Date.now() / 1000 - fs.statSync(path.join(to.cache, 'memo/used')).mtimeMs / 1000;
  assert.ok(age < MONTH / 2, `an imported memo is dated ${age}s ago, so the sweep would drop it`);
});

test('no bundle comes from a checkout whose last full verify did not pass', (t) => {
  for (const options of [{ passed: false }, { passedBeforeStart: true }]) {
    const m = machine(t, options);
    const out = run(m, 'export', path.join(path.dirname(m.root), 'formal.tgz'));
    assert.equal(out.status, 1, JSON.stringify(options));
    assert.match(out.stderr, /no full \.\/formal\/verify\.sh has passed/);
  }
});

test('verify.sh stamps a full run as it starts and only as it passes', () => {
  const verify = fs.readFileSync(path.resolve(__dirname, '../../formal/verify.sh'), 'utf8');
  const all = verify.slice(verify.indexOf('\n  all)'));
  const started = all.indexOf('touch "$OUT/.started"');
  const prepare = all.indexOf('timed prepare');
  const finish = all.indexOf('timed finish');
  const passed = all.indexOf('touch "$OUT/.passed"');
  assert.ok(started >= 0 && started < prepare, '.started is stamped before the run reads a memo');
  assert.ok(all.indexOf('rm -f "$OUT/.passed"') < started, 'a resumed run forgets the last pass first');
  assert.ok(passed > finish, '.passed is stamped only after finish');
  assert.match(verify, /\[ -f "\$OUT\/steps\.\$i\.log" \] && kept "\$OUT\/steps\/\$i\/\.key"/,
    'a schedule shard is kept only with the log the levels gate reads');
});

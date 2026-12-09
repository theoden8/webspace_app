const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { scriptOf } = require('./helpers/script_of');

function runner(t, { script = (text) => text } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'formal-runner-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const root = path.resolve(__dirname, '../..');
  const formal = path.join(dir, 'formal');
  const bin = path.join(dir, 'bin');
  const model = path.join(dir, 'model');
  for (const folder of [formal, bin, model]) fs.mkdirSync(folder);
  for (const name of fs.readdirSync(path.join(root, 'formal'))) {
    if (/\.(tla|cfg)$/.test(name) || name === 'coverage_carry.py') {
      fs.copyFileSync(path.join(root, 'formal', name), path.join(formal, name));
    }
    if (name === 'check.sh') {
      fs.writeFileSync(path.join(formal, name),
        script(fs.readFileSync(path.join(root, 'formal', name), 'utf8')), { mode: 0o755 });
    }
  }
  // The split's rule is the proofs' own; the fixture's worlds have no recorded times.
  fs.mkdirSync(path.join(formal, 'proofs'));
  fs.copyFileSync(path.join(root, 'formal/proofs/proof_shards.py'), path.join(formal, 'proofs/proof_shards.py'));
  fs.writeFileSync(path.join(formal, 'tlc_times.tsv'), '# none\n');
  fs.writeFileSync(path.join(model, 'activation_tables.tla'), '');
  fs.writeFileSync(path.join(model, 'checks.tsv'), '');
  fs.writeFileSync(path.join(dir, 'tla2tools.jar'), 'stub');
  // The pinned fetch would replace the stub jar, as java is stubbed below.
  fs.writeFileSync(path.join(formal, 'fetch_tla2tools.sh'), '#!/bin/sh\n', { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'java'), `#!${process.execPath}\n` + scriptOf(() => {
    const fs = require('node:fs');
    const path = require('node:path');
    const args = process.argv.slice(2);
    const config = path.basename(args[args.indexOf('-config') + 1]);
    const workers = Number(args[args.indexOf('-workers') + 1]);
    const flag = (name) => (args.includes(name) ? args[args.indexOf(name) + 1] : null);
    const metadir = flag('-metadir');
    const record = (event) => fs.appendFileSync(process.env.TLC_TEST_CALLS,
      JSON.stringify({
        event, config, workers, pid: process.pid,
        checkpoint: flag('-checkpoint'), metadir, recover: flag('-recover'),
        kept: metadir && fs.existsSync(metadir)
          ? fs.readdirSync(metadir).filter((f) => fs.statSync(path.join(metadir, f)).isDirectory()).sort()
          : [],
      }) + '\n');
    record('start');
    // TLC writes a checkpoint as a dated directory under its metadir, a
    // trace file for each worker, and recovers one only with as many workers.
    const spec = path.basename(args[args.length - 1], '.tla');
    const recovering = flag('-recover');
    if (recovering) {
      const traces = fs.readdirSync(recovering).filter((f) => f.startsWith(`${spec}-`));
      const wrote = Array.from({ length: workers }, (_, i) => `${spec}-${i}.chkpt`);
      if (traces.length !== workers || !wrote.every((f) => traces.includes(f))) {
        record('end');
        console.log(`Error: java.io.FileNotFoundException: ${workers} workers recover ${traces}`);
        process.exitCode = 1;
        return;
      }
    }
    if (process.env.TLC_TEST_CHECKPOINTS === 'true') {
      const at = path.join(metadir, '26-11-25-14-10-06');
      fs.mkdirSync(at, { recursive: true });
      const files = ['queue.chkpt', 'vars.chkpt'];
      for (let i = 0; i < workers; i++) files.push(`${spec}-${i}.chkpt`);
      for (const file of files) fs.writeFileSync(path.join(at, file), '');
    }
    console.log('Progress(1): 100 states generated, 50 distinct states found');
    setTimeout(() => {
      record('end');
      if (process.env.TLC_TEST_FAIL === 'true') {
        console.log('Error: planted backend failure');
        process.exitCode = 1;
        return;
      }
      const verdicts = {
        'kernel.cfg': 'No error has been found',
        'kernel_conflict_repaint.cfg': 'Temporal properties were violated',
        'kernel_conflict_evict.cfg': 'Inv_CurrentLoaded is violated',
        'kernel_conflict_contaminate.cfg': 'Inv_JarMatchesVisible is violated',
      };
      console.log(verdicts[config]);
      // A recovered run counts only what it took after its checkpoint.
      if (args.includes('-coverage')) {
        console.log('The coverage statistics at 2026-01-01 00:00:00');
        console.log(`<${recovering ? 'Late' : 'Early'} line 1, col 1 to line 1, col 1 of module kernel>: 1:1`);
        console.log('End of statistics (please note that for performance reasons large models');
        console.log('are best checked with coverage and cost statistics disabled).');
      }
    }, Number(process.env.TLC_TEST_DELAY));
  }), { mode: 0o755 });
  const calls = path.join(dir, 'calls.jsonl');
  return {
    events: () => fs.existsSync(calls)
      ? fs.readFileSync(calls, 'utf8').trim().split('\n').map((s) => JSON.parse(s)) : [],
    recorded: (rows) => fs.writeFileSync(path.join(formal, 'tlc_times.tsv'),
      rows.map(([name, seconds]) => `${name}\t${seconds}\n`).join('')),
    memo: path.join(dir, 'cache', 'memo'),
    times: path.join(dir, 'cache', 'times'),
    states: path.join(formal, 'states'),
    checkpoints: path.join(dir, 'cache', 'checkpoints'),
    run({
      section = 'GOOD', delay = 0, failure = false, shard = '0/1', rerun = false, deadline = 0,
      budget = 0, checkpoint = 0, writesCheckpoints = false,
    } = {}) {
      const result = spawnSync('bash', [path.join(formal, 'check.sh')], {
        env: {
          ...process.env,
          PATH: `${bin}${path.delimiter}${process.env.PATH}`,
          FORMAL_MODEL: model,
          FORMAL_CACHE: path.join(dir, 'cache'),
          TLA2TOOLS_JAR: path.join(dir, 'tla2tools.jar'),
          FORMAL_ONLY: section,
          FORMAL_SHARD: shard,
          FORMAL_SLOTS: '4',
          FORMAL_PROGRESS_SECONDS: '1',
          FORMAL_RERUN: rerun ? '1' : '',
          FORMAL_DEADLINE: String(deadline),
          FORMAL_RUN_BUDGET: String(budget),
          TLC_TEST_CALLS: calls,
          TLC_TEST_DELAY: String(delay),
          TLC_TEST_FAIL: String(failure),
          FORMAL_CHECKPOINT_MINUTES: String(checkpoint),
          TLC_TEST_CHECKPOINTS: String(writesCheckpoints),
        },
        encoding: 'utf8',
        timeout: 15000,
      });
      assert.ifError(result.error);
      assert.equal(result.signal, null);
      return result;
    },
  };
}

test('a sole cold TLC check uses every core and its result is reused', (t) => {
  const check = runner(t);
  const first = check.run();
  assert.equal(first.status, 0, first.stdout + first.stderr);
  assert.match(first.stdout, /TALLY holds=1 caught=0 reached=0/);
  assert.equal(check.events()[0].workers, 4);
  const second = check.run();
  assert.equal(second.status, 0, second.stdout + second.stderr);
  assert.match(second.stdout, /\(remembered\)/);
  assert.match(second.stdout, /TALLY holds=1 caught=0 reached=0/);
  assert.equal(check.events().length, 2, 'a cache hit must not launch Java');
});

test('cold model shards cover every check once and preserve the combined tally', (t) => {
  const check = runner(t);
  const outputs = ['0/2', '1/2'].map((shard) => {
    const result = check.run({ section: 'NEGATIVE', shard });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return result.stdout;
  });
  const checks = check.events().filter((e) => e.event === 'start').map((e) => e.config);
  assert.deepEqual(checks.sort(), [
    'kernel_conflict_contaminate.cfg', 'kernel_conflict_evict.cfg', 'kernel_conflict_repaint.cfg',
  ]);
  assert.equal(outputs.flatMap((s) => s.match(/^RESULT\t.*$/gm) ?? []).length, 3);
  const whole = check.run({ section: 'NEGATIVE' });
  assert.equal(whole.status, 0, whole.stdout + whole.stderr);
  assert.match(whole.stdout, /TALLY holds=0 caught=3 reached=0/);
  assert.equal(check.events().filter((e) => e.event === 'start').length, 3);
});

test('a forced cold run executes TLC even when a valid cache exists', (t) => {
  const check = runner(t);
  assert.equal(check.run().status, 0);
  const cold = check.run({ rerun: true });
  assert.equal(cold.status, 0, cold.stdout + cold.stderr);
  assert.doesNotMatch(cold.stdout, /remembered/);
  assert.equal(check.events().filter((e) => e.event === 'start').length, 2);
});

test('cold checks share the cores and print progress before completing', (t) => {
  const check = runner(t);
  const result = check.run({ section: 'NEGATIVE', delay: 1800 });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /TALLY holds=0 caught=3 reached=0/);
  assert.match(result.stdout, /RUN +kernel_conflict_repaint.cfg: 2 workers/);
  assert.match(result.stdout, /Progress\(1\): 100 states generated/);
  let active = 0;
  let peak = 0;
  for (const event of check.events()) {
    assert.equal(event.workers, 2);
    active += event.event === 'start' ? event.workers : -event.workers;
    peak = Math.max(peak, active);
    assert.ok(active <= 4, 'the pool exceeded its core budget');
  }
  assert.equal(peak, 4, 'independent checks should run concurrently');
  assert.equal(active, 0);
});

test('failed TLC checks remain failures and are not remembered', (t) => {
  const check = runner(t);
  const failed = check.run({ failure: true });
  assert.equal(failed.status, 1, failed.stdout + failed.stderr);
  assert.match(failed.stdout + failed.stderr, /FAIL: kernel.cfg/);
  assert.deepEqual(fs.readdirSync(check.memo), []);
  assert.deepEqual(fs.readdirSync(check.times), [],
    'a run that did not behave keeps no time to size the next by');
  const retry = check.run();
  assert.equal(retry.status, 0, retry.stdout + retry.stderr);
  assert.equal(check.events().length, 4, 'the failed check must run again');
});

test('recorded timings still prioritize the expensive check within the core budget', (t) => {
  const check = runner(t);
  fs.mkdirSync(check.times, { recursive: true });
  for (const [name, seconds] of [
    ['kernel_conflict_repaint', 90],
    ['kernel_conflict_evict', 5],
    ['kernel_conflict_contaminate', 5],
  ]) fs.writeFileSync(path.join(check.times, name), `${seconds} 1\n`);
  const result = check.run({ section: 'NEGATIVE', delay: 200 });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  const starts = check.events().filter((e) => e.event === 'start');
  const workers = Object.fromEntries(starts.map((e) => [e.config, e.workers]));
  assert.deepEqual(workers, {
    'kernel_conflict_repaint.cfg': 3,
    'kernel_conflict_evict.cfg': 1,
    'kernel_conflict_contaminate.cfg': 1,
  });
});

test('a run whose last time would end past the deadline is deferred, and the next suite runs only it', (t) => {
  const check = runner(t);
  fs.mkdirSync(check.times, { recursive: true });
  for (const [name, seconds] of [
    ['kernel_conflict_repaint', 9000],
    ['kernel_conflict_evict', 5],
    ['kernel_conflict_contaminate', 5],
  ]) fs.writeFileSync(path.join(check.times, name), `${seconds} 1\n`);
  const cut = check.run({ section: 'NEGATIVE', delay: 200, deadline: 100 });
  assert.equal(cut.status, 3, cut.stdout + cut.stderr);
  assert.match(cut.stdout, /DEFER +kernel_conflict_repaint\.cfg/);
  assert.match(cut.stderr, /DEFERRED past FORMAL_DEADLINE: kernel_conflict_repaint\.cfg/);
  assert.deepEqual(check.events().filter((e) => e.event === 'start').map((e) => e.config).sort(),
    ['kernel_conflict_contaminate.cfg', 'kernel_conflict_evict.cfg']);
  const rest = check.run({ section: 'NEGATIVE', delay: 200 });
  assert.equal(rest.status, 0, rest.stdout + rest.stderr);
  assert.match(rest.stdout, /TALLY holds=0 caught=3 reached=0/);
  const starts = check.events().filter((e) => e.event === 'start').map((e) => e.config);
  assert.deepEqual(starts.slice(2), ['kernel_conflict_repaint.cfg'],
    'the runs that ended are remembered; only the deferred one starts');
});

test('a run budget gives a run at least the workers its last time needs to end within it', (t) => {
  for (const [budget, expected] of [[0, 2], [20, 3]]) {
    const check = runner(t);
    fs.mkdirSync(check.times, { recursive: true });
    for (const name of ['kernel_conflict_repaint', 'kernel_conflict_evict', 'kernel_conflict_contaminate']) {
      fs.writeFileSync(path.join(check.times, name), '60 1\n');
    }
    const result = check.run({ section: 'NEGATIVE', budget });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    assert.deepEqual(
      [...new Set(check.events().filter((e) => e.event === 'start').map((e) => e.workers))],
      [expected],
      budget
        ? 'sixty core-seconds in twenty seconds take three workers, the cap beside other runs'
        : 'an even split of four cores');
  }
});

test('a cold cache takes the recorded times, so the deadline still defers', (t) => {
  const check = runner(t);
  check.recorded([['kernel_conflict_repaint', 9000], ['kernel_conflict_evict', 5],
    ['kernel_conflict_contaminate', 5]]);
  const cut = check.run({ section: 'NEGATIVE', delay: 200, deadline: 100 });
  assert.equal(cut.status, 3, cut.stdout + cut.stderr);
  assert.match(cut.stdout, /DEFER +kernel_conflict_repaint\.cfg/);
});

test('model shards split the worlds by recorded time, not by their order', (t) => {
  const check = runner(t);
  check.recorded([['kernel_conflict_repaint', 9000], ['kernel_conflict_evict', 5000],
    ['kernel_conflict_contaminate', 4000]]);
  const ran = (shard) => {
    const result = check.run({ section: 'NEGATIVE', shard });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return [...result.stdout.matchAll(/^RESULT\t\d+\t(\S+)\t/gm)].map((m) => m[1]).sort();
  };
  assert.deepEqual(ran('0/2'), ['kernel_conflict_repaint']);
  assert.deepEqual(ran('1/2'), ['kernel_conflict_contaminate', 'kernel_conflict_evict']);
});

// A suite a restart cuts short resumes each TLC run from its last checkpoint,
// kept in a directory named for the run's inputs; one that ends leaves none.
const starts = (check) => check.events().filter((e) => e.event === 'start');

test('without checkpoints a run keeps its states with the suite and checkpoints never', (t) => {
  const check = runner(t);
  assert.equal(check.run().status, 0);
  const [start] = starts(check);
  assert.equal(start.checkpoint, '0');
  assert.equal(start.recover, null);
  assert.match(start.metadir, /\/states\/run\.[^/]+\/kernel\.states$/);
});

test('with checkpoints a run keeps them under its key, and one that ends leaves none', (t) => {
  const check = runner(t);
  const result = check.run({ checkpoint: 30, writesCheckpoints: true });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  const [start] = starts(check);
  assert.equal(start.checkpoint, '30');
  assert.equal(start.recover, null, 'a cold run has nothing to recover');
  assert.equal(path.dirname(start.metadir), check.checkpoints);
  assert.equal(fs.existsSync(start.metadir), false, 'a run that ended left its checkpoint');
});

/** The files of a checkpoint <workers> wrote for kernel.tla. */
const checkpointFiles = (workers) =>
  ['queue.chkpt', 'vars.chkpt', ...Array.from({ length: workers }, (_, i) => `kernel-${i}.chkpt`)];

/** A checkpoint a restart left for the run of kernel.cfg, at its key. */
function leftCheckpoint(check, { workers = 4 } = {}) {
  assert.equal(check.run({ checkpoint: 30 }).status, 0);
  const at = path.join(starts(check)[0].metadir, '26-11-25-14-10-06');
  fs.mkdirSync(at, { recursive: true });
  for (const file of checkpointFiles(workers)) fs.writeFileSync(path.join(at, file), '');
  return at;
}

test('a run whose key holds a checkpoint recovers from it', (t) => {
  const check = runner(t);
  const at = leftCheckpoint(check);
  const result = check.run({ checkpoint: 30, rerun: true });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(starts(check)[1].recover, at);
  assert.deepEqual(starts(check)[1].kept, [path.basename(at)]);
  assert.equal(fs.existsSync(at), false, 'the recovered run left its checkpoint');
});

test('a checkpoint TLC did not finish writing is not recovered from', (t) => {
  const check = runner(t);
  const at = leftCheckpoint(check);
  fs.rmSync(path.join(at, 'vars.chkpt'));
  assert.equal(check.run({ checkpoint: 30, rerun: true }).status, 0);
  assert.equal(starts(check)[1].recover, null);
  assert.deepEqual(starts(check)[1].kept, [], 'the unfinished checkpoint was kept');
});

test('of two checkpoints the older is deleted as the run recovers the newer', (t) => {
  const check = runner(t);
  const at = leftCheckpoint(check);
  const older = path.join(path.dirname(at), '26-11-25-13-00-00');
  fs.mkdirSync(older);
  for (const file of checkpointFiles(4)) fs.writeFileSync(path.join(older, file), '');
  assert.equal(check.run({ checkpoint: 30, rerun: true }).status, 0);
  assert.equal(starts(check)[1].recover, at);
  assert.deepEqual(starts(check)[1].kept, [path.basename(at)]);
});

test('a run recovers with as many workers as wrote its checkpoint', (t) => {
  const check = runner(t);
  const at = leftCheckpoint(check, { workers: 2 });
  const result = check.run({ checkpoint: 30, rerun: true });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(starts(check)[1].recover, at);
  assert.equal(starts(check)[1].workers, 2, 'the plan would give the sole run all 4');
});

test('a checkpoint missing a worker\'s trace, or written by more workers than the pool has, is run afresh', (t) => {
  for (const [workers, plant] of [[3, 'kernel-1.chkpt'], [6, null]]) {
    const check = runner(t);
    const at = leftCheckpoint(check, { workers });
    if (plant) fs.rmSync(path.join(at, plant));
    const result = check.run({ checkpoint: 30, rerun: true });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    assert.equal(starts(check)[1].recover, null, `${workers} workers, ${plant} gone`);
    assert.equal(starts(check)[1].workers, 4);
    assert.deepEqual(starts(check)[1].kept, []);
  }
});

test('planted: a runner that recovers with the plan\'s workers is caught', (t) => {
  const check = runner(t, { script: (text) => text.replace('then w="$workers"; else', 'then :; else') });
  leftCheckpoint(check, { workers: 2 });
  const result = check.run({ checkpoint: 30, rerun: true });
  assert.notEqual(result.status, 0, 'the plant changed nothing');
  assert.match(result.stdout, /FileNotFoundException/);
});

test('planted: a runner that keeps stale checkpoints is caught', (t) => {
  const check = runner(t, { script: (text) => text.replace(/\n {4}for d in "\$meta"\/\*\/;[^\n]*/, '') });
  const at = leftCheckpoint(check);
  fs.rmSync(path.join(at, 'vars.chkpt'));
  assert.equal(check.run({ checkpoint: 30, rerun: true }).status, 0);
  assert.deepEqual(starts(check)[1].kept, [path.basename(at)], 'the plant changed nothing');
});

test('planted: a runner that never passes -recover is caught', (t) => {
  const check = runner(t, { script: (text) => text.replace(' ${recover:+-recover "$recover"}', '') });
  leftCheckpoint(check);
  assert.equal(check.run({ checkpoint: 30, rerun: true }).status, 0);
  assert.equal(starts(check)[1].recover, null, 'the plant changed nothing');
});

test('a run directory a restart left behind is pruned, one in use is not', (t) => {
  const check = runner(t);
  fs.mkdirSync(check.states, { recursive: true });
  const left = path.join(check.states, 'run.left');
  const live = path.join(check.states, 'run.live');
  for (const dir of [left, live]) fs.mkdirSync(dir);
  fs.writeFileSync(path.join(left, 'owner'), 'another-boot 1\n');
  const boot = fs.existsSync('/proc/sys/kernel/random/boot_id')
    ? fs.readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim() : '-';
  fs.writeFileSync(path.join(live, 'owner'), `${boot} ${process.pid}\n`);
  assert.equal(check.run().status, 0);
  assert.equal(fs.existsSync(left), false, 'a directory from another boot stayed');
  assert.equal(fs.existsSync(live), true, 'a directory a live suite holds was pruned');
});

// A recovered run's coverage counts only what it took after its checkpoint:
// the segment a restart cut short hands on its report (coverage_carry.py).
const covering = (text) => text.replace(
  'local covered=-; [ -z "${COVERAGE:-}" ] || covered=on', 'local covered=on');
const report = (action) => [
  'The coverage statistics at 2026-01-01 00:00:00',
  `<${action} line 1, col 1 to line 1, col 1 of module kernel>: 1:1`,
  'End of statistics (please note that for performance reasons large models',
  'are best checked with coverage and cost statistics disabled).'];

/** A checkpoint a restart left for a coverage run, and the log its segment wrote. */
function cutShort(check, segment) {
  const at = leftCheckpoint(check);
  if (segment) fs.writeFileSync(path.join(path.dirname(at), 'segment.out'), segment.join('\n') + '\n');
  return at;
}
const kept = (check) => fs.readdirSync(check.memo).map((f) => fs.readFileSync(path.join(check.memo, f), 'utf8'));

test('a recovered coverage run counts what its cut-short segment took before the checkpoint', (t) => {
  const check = runner(t, { script: covering });
  const at = cutShort(check, ['Checkpointing completed at (x)', ...report('Early')]);
  const result = check.run({ checkpoint: 30, rerun: true });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(starts(check)[1].recover, at);
  const [log] = kept(check);
  assert.match(log, /<Late /);
  assert.match(log, /Coverage carried from a run a restart cut short\n.*\n<Early /);
});

test('a coverage run whose segment printed no report after its checkpoint starts afresh', (t) => {
  for (const segment of [[...report('Early'), 'Checkpointing completed at (x)'], null]) {
    const check = runner(t, { script: covering });
    cutShort(check, segment);
    const result = check.run({ checkpoint: 30, rerun: true });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    assert.equal(starts(check)[1].recover, null, segment ? 'a report before the checkpoint' : 'no segment');
    assert.doesNotMatch(kept(check)[0], /Coverage carried/);
  }
});

test('a kept coverage run recovered with nothing carried runs again', (t) => {
  const check = runner(t, { script: covering });
  assert.equal(check.run().status, 0);
  const [file] = fs.readdirSync(check.memo);
  fs.appendFileSync(path.join(check.memo, file), 'Starting recovery from checkpoint x\n');
  assert.equal(check.run().status, 0);
  assert.equal(starts(check).length, 2, 'the stale run was remembered');
  assert.equal(check.run().status, 0);
  assert.equal(starts(check).length, 2, 'the rerun was not remembered');
});

test('planted: a runner that does not hand on a segment\'s coverage is caught', (t) => {
  const check = runner(t, {
    script: (text) => covering(text).replace(
      'python3 -I coverage_carry.py carry "$meta/segment.out" "$meta/carried"', 'true'),
  });
  cutShort(check, ['Checkpointing completed at (x)', ...report('Early')]);
  assert.equal(check.run({ checkpoint: 30, rerun: true }).status, 0);
  assert.doesNotMatch(kept(check)[0], /<Early /, 'the plant changed nothing');
});

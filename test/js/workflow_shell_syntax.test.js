// Structural gate: the shell blocks embedded in the CI workflow must parse.
//
// The Linux integration-test step wraps its whole loop in a single-quoted
// `bash -c '...'` string inside the YAML. That makes an apostrophe anywhere
// inside — including in a comment — terminate the string early, and the block
// dies at runtime with "syntax error: unexpected end of file". It cost a full
// CI cycle to find once (a comment reading "the WebView's own media gates"),
// and nothing in `yaml` validation or a Dart/JS test would catch it: the YAML
// is still well-formed, the damage is one layer down in the shell.
//
// This test extracts each embedded block and runs `bash -n` (parse only, no
// execution) over it, so the next stray quote fails here in seconds instead.
//
// Every run block also parses under the shell that runs it, the plan job's
// guards hold, and every integration step waits on the plan's integration
// output.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const YAML = require('yaml');
const { read } = require('./helpers/source');

const WORKFLOW = '.github/workflows/build-and-test.yml';

// Pull out every `bash -c '` ... `'` block: the body runs from the line after
// the opener to the line whose only non-whitespace character is the closing
// quote.
function extractSingleQuotedShellBlocks(text) {
  const lines = text.split('\n');
  const blocks = [];
  for (let i = 0; i < lines.length; i++) {
    if (!/bash -c '\s*$/.test(lines[i])) continue;
    let end = -1;
    for (let j = i + 1; j < lines.length; j++) {
      if (lines[j].trim() === "'") { end = j; break; }
    }
    assert.notEqual(end, -1,
      `unterminated "bash -c '" block starting at ${WORKFLOW}:${i + 1}`);
    blocks.push({ startLine: i + 2, body: lines.slice(i + 1, end).join('\n') });
    i = end;
  }
  return blocks;
}

const workflowText = read(WORKFLOW);

/** A job's block: its header line up to the next job's. */
function job(text, id) {
  const start = text.indexOf(`\n  ${id}:\n`);
  assert.notEqual(start, -1, `${id} job not found`);
  const rest = text.slice(start + 1);
  const next = rest.search(/\n {2}[a-z][a-z-]*:\n/);
  return next === -1 ? rest : rest.slice(0, next);
}

const blocks = extractSingleQuotedShellBlocks(workflowText);

test('the workflow embeds at least one single-quoted shell block', () => {
  // Guards the extractor itself: if the workflow is restructured so no block
  // matches, the syntax assertions below would pass vacuously.
  assert.ok(blocks.length > 0,
    'found no `bash -c \'...\'` blocks — has the workflow changed shape?');
});

for (const block of blocks) {
  test(`shell block at ${WORKFLOW}:${block.startLine} parses`, () => {
    // An apostrophe inside would have ended the YAML-level quoting, so the
    // body we extracted can never legitimately contain one.
    const apostrophe = block.body.indexOf("'");
    if (apostrophe !== -1) {
      const line = block.body.slice(0, apostrophe).split('\n').length;
      const text = block.body.split('\n')[line - 1];
      assert.fail(
        `apostrophe inside the single-quoted block (relative line ${line}): `
        + `${text.trim()}\nIt terminates the \`bash -c '...'\` string; reword `
        + 'to avoid it (e.g. "the WebView media gates", not "the WebView’s").',
      );
    }
    const tmp = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'wf-sh-')), 'block.sh');
    fs.writeFileSync(tmp, block.body);
    try {
      execFileSync('bash', ['-n', tmp], { stdio: 'pipe' });
    } catch (e) {
      assert.fail(`bash -n rejected the block: ${e.stderr?.toString().trim()}`);
    } finally {
      fs.rmSync(path.dirname(tmp), { recursive: true, force: true });
    }
  });
}

// Which shell runs a step: its own `shell`, else the job's or the workflow's
// default, else what GitHub picks, `sh` (dash) inside a container job and
// `bash` on the runner. A bash-only form in an `sh` step, such as a
// here-string, is a syntax error only when the step runs (BUG-034), so each
// block is parsed by the shell that will run it.
function stepShell(workflow, job, step) {
  const shell = step.shell ?? job.defaults?.run?.shell ?? workflow.defaults?.run?.shell
      ?? (job.container ? 'sh' : 'bash');
  return shell.split(/\s+/)[0];
}

function hasDash() {
  try {
    execFileSync('dash', ['-c', ':'], { stdio: 'pipe' });
    return true;
  } catch (e) {
    if (e.code === 'ENOENT') return false;
    throw e;
  }
}

test('every run block parses under the shell that runs it', (t) => {
  if (!hasDash()) {
    if (process.env.CI === 'true') assert.fail('dash is needed to parse the sh steps');
    t.skip('no dash on PATH');
    return;
  }
  const parser = { sh: 'dash', bash: 'bash' };
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wf-run-'));
  const failures = [];
  let parsed = 0;
  try {
    for (const source of [WORKFLOW]) {
      const workflow = YAML.parse(read(source));
      const jobs = workflow.jobs ?? { composite: { steps: workflow.runs.steps } };
      let sourceParsed = 0;
      for (const [jobName, job] of Object.entries(jobs)) {
        for (const [i, step] of (job.steps ?? []).entries()) {
          if (typeof step.run !== 'string') continue;
          const shell = stepShell(workflow, job, step);
          if (!parser[shell]) continue;
          const file = path.join(dir, `${jobName}-${i}.sh`);
          fs.writeFileSync(file, step.run.replace(/\$\{\{[^}]*\}\}/g, 'X'));
          try {
            execFileSync(parser[shell], ['-n', file], { stdio: 'pipe' });
          } catch (e) {
            failures.push(`${source} / ${jobName} / ${step.name ?? `step ${i}`} (${shell}): `
                + `${e.stderr?.toString().trim()}`);
          }
          parsed++;
          sourceParsed++;
        }
      }
      assert.ok(sourceParsed > 0, `no run blocks parsed in ${source}`);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
  assert.ok(parsed > 20, `parsed only ${parsed} run blocks; has the workflow changed shape?`);
  assert.deepEqual(failures, []);
});

// The `[ci-only: ...]` marker exists so a bisection that reads one tier does
// not pay for the rest. Its failure modes are asymmetric: a job that
// wrongly runs costs runner minutes, a job that wrongly skips costs coverage
// silently, and a marker left in a merged commit could silence master
// forever. So the guardrails are gated rather than trusted.
test('every heavy job is gated on the plan job', () => {
  const text = read(WORKFLOW);
  for (const [job, output] of [
    ['tests', 'tests'],
    ['build-android', 'android'],
    ['build-ios', 'ios'],
    ['build-linux', 'linux'],
    ['build-macos', 'macos'],
    ['screenshots-android', 'screenshots'],
    ['screenshots-ios', 'screenshots'],
    ['screenshots-macos', 'screenshots'],
    ['screenshots-linux', 'screenshots'],
  ]) {
    const block = YAML.parse(text).jobs[job];
    assert.ok(
      [block.needs].flat().includes('plan'),
      `${job} does not depend on the plan job, so its guard cannot be read`,
    );
    assert.match(
      block.if,
      new RegExp(`needs\\.plan\\.outputs\\.${output} === ?'true'`.replace('===', '==')),
      `${job} is not gated on needs.plan.outputs.${output}`,
    );
  }
});

test('the ci-only marker is honoured on pull requests only', () => {
  const text = read(WORKFLOW);
  const plan = text.slice(text.indexOf('\n  plan:\n'), text.indexOf('\n  tests:\n'));
  assert.match(
    plan,
    /if \[ "\$\{\{ github\.event_name \}\}" = pull_request \]; then/,
    'the plan job reads the marker outside a pull_request guard; a marker ' +
      'that survives a merge would then silence master',
  );
  assert.match(
    plan,
    /ci-only/,
    'the plan job no longer parses a ci-only marker',
  );
  // Comma-delimited matching, so `apple` cannot be enabled by `pineapple`.
  assert.match(
    plan,
    /case ",\$only," in/,
    'token matching is not comma-delimited, so one token can enable another',
  );
});

// PASSKEY-012 runs inside the Android job rather than a job of its own, so no
// plan token guards it and nothing above would notice the step going missing.
test('the Android job runs the passkey gate', () => {
  assert.ok(
    /\n +bash scripts\/run_android_passkey_tests\.sh\n/.test(job(read(WORKFLOW), 'build-android')),
    'build-android no longer runs scripts/run_android_passkey_tests.sh',
  );
});

// A job with no cap runs to GitHub's six hours when something below it hangs:
// an emulator that never settles a call, a WebView deadlocked under Dart's own
// timeouts. One did, 328 minutes into an emulator step, and every push behind
// it queued. So every job carries a cap, and every step that boots a device
// or drives a tier carries its own, under its job's.
test('no job or device step can run unbounded', () => {
  const { jobs } = YAML.parse(read(WORKFLOW));
  const device = /android-emulator|emulator-runner|android_desktop_emulator|simctl bootstatus|integration_test\/|WS_REAL_TOR|screen_share\/check|egress_relay\/check|xcodebuild test/;
  const missing = [];
  for (const [id, j] of Object.entries(jobs)) {
    if (j['timeout-minutes'] === undefined) missing.push(`${id} has no timeout-minutes`);
    for (const step of j.steps ?? []) {
      if (device.test(JSON.stringify(step)) && step['timeout-minutes'] === undefined) {
        missing.push(`${id} / ${step.name} has no timeout-minutes`);
      }
    }
  }
  assert.deepEqual(missing, []);
});

// The integration tiers are steps inside the jobs they test, so no job guard
// keeps them off a pull request: each step names the plan's integration output
// itself, and a step that drives integration_test/, an emulator or a real tor
// without it runs on every push.
test('every integration step waits on the integration output', () => {
  const { jobs } = YAML.parse(read(WORKFLOW));
  const drives = /integration_test\/|run_android_|android_desktop_emulator|android-emulator|WS_REAL_TOR|screen_share\/check|egress_relay\/check|egress_guard/;
  const unguarded = [];
  let found = 0;
  for (const [id, j] of Object.entries(jobs)) {
    if (id.startsWith('screenshots')) continue;
    for (const step of j.steps ?? []) {
      const text = JSON.stringify(step);
      if (!drives.test(text)) continue;
      found++;
      if (!/needs\.plan\.outputs\.integration == 'true'/.test(step.if ?? '')) unguarded.push(`${id} / ${step.name}`);
    }
  }
  assert.ok(found > 10, `found only ${found} integration steps; has the workflow changed shape?`);
  assert.deepEqual(unguarded, []);
});

// A release cannot go green without its store screenshots (docs/releasing.md),
// so which runs make them is decided once, by the plan job, from the event and
// the version line. A step gated on the event by hand would skip the release
// PR and nothing would fail: YAML has no type for "this step makes a
// screenshot".
test('optional jobs run on a manual run and on a release PR, decided by plan '
    + '(SCREENSHOT-004)', () => {
  const text = read(WORKFLOW);
  assert.ok(
    !/\n\s+if: github\.event_name == 'workflow_dispatch'/.test(text),
    "a step is gated on workflow_dispatch by hand; gate it on a needs.plan output",
  );
  const start = text.indexOf('\n  plan:\n');
  const plan = text.slice(start, text.indexOf('\n  tests:\n'));
  assert.match(plan, /\n {6}screenshots: \$\{\{ steps\.pick\.outputs\.screenshots \}\}\n/);
  assert.match(plan, /sed -n 's\/\^version: \/\/p' pubspec\.yaml/,
    'the plan job no longer reads the version line, so a release PR would skip the optional jobs');
  for (const job of ['tests', 'android', 'ios', 'linux', 'macos']) {
    assert.match(plan, new RegExp(`\\n\\s+pick ${job} true\\n`),
      `${job} no longer runs on every push`);
  }
  for (const job of ['screenshots']) {
    assert.match(plan, new RegExp(`\\n\\s+pick ${job} "\\$release"\\n`),
      `${job} no longer follows the release decision`);
  }
  assert.match(plan,
    /elif \[ "\$\{\{ inputs\.screenshots_only \}\}" = true \]; then\n\s+only=screenshots\n/,
    'the screenshots_only input is no longer the [ci-only: screenshots] marker');  // A release cannot go green without the integration tiers (docs/releasing.md):
  // a release PR turns them on and drops any marker that would skip a job.
  const release = plan.slice(plan.indexOf('release_pr=true'));
  assert.match(release, /if \[ "\$\{release_pr:-false\}" = true \]; then\n\s+integration=true\n/,
    'a release PR no longer runs the integration steps');
  assert.match(release, /only=""\n/, 'a ci-only marker can still skip a job on a release PR');
});

// A device's set is a job of its own so a screenshots-only run takes them all
// at once, and the merge job is what makes them one download. A set whose job
// the merge does not wait for is uploaded after the merge ran and is missing
// from it, with every job green.
test('every device feeds the one screenshots artifact (SCREENSHOT-004)', () => {
  const text = read(WORKFLOW);
  const merge = job(text, 'screenshots');
  assert.match(merge, /pattern: '\*-screenshots'/);
  const needs = merge.match(/\n {4}needs: \[([^\]]*)\]/)[1].split(',').map((n) => n.trim());
  for (const id of ['screenshots-android', 'screenshots-ios', 'screenshots-macos', 'screenshots-linux']) {
    assert.ok(needs.includes(id), `the screenshots merge does not wait for ${id}`);
    assert.match(job(text, id), /\n +name: [^\n]*-screenshots\n/,
      `${id} uploads no *-screenshots artifact for the merge to take`);
  }
  const ios = job(text, 'screenshots-ios');
  for (const device of ['iphone', 'ipad']) {
    assert.match(ios, new RegExp(`\\n +- device: ${device}\\n`),
      `the iOS screenshot matrix has no ${device}`);
  }
  assert.match(ios, /name: \$\{\{ matrix\.device \}\}-screenshots\n/);
  assert.match(ios, /name: \$\{\{ matrix\.device \}\}-framed-screenshots\n/,
    'the iOS framed sets no longer reach the merge');
});

// A device's set starts with the build jobs, not after a test tier, and sets
// its platform up the way that platform's build does, through one action in
// .github/actions/: a screenshot job with a toolchain of its own drifts from
// the build it is meant to show.
const SCREENSHOT_BUILDS = {
  'screenshots-android': 'build-android',
  'screenshots-ios': 'build-ios',
  'screenshots-macos': 'build-macos',
  'screenshots-linux': 'build-linux',
};

/** The toolchain actions a job's steps use. */
function toolchains(block) {
  return (block.steps ?? []).map((step) => step.uses ?? '')
    .filter((uses) => /^\.\/\.github\/actions\/[a-z-]+-toolchain$/.test(uses));
}

/** What the rule above finds wrong in [workflow], parsed. */
function screenshotJobProblems(workflow) {
  const problems = [];
  for (const [id, build] of Object.entries(SCREENSHOT_BUILDS)) {
    const block = workflow.jobs[id];
    const needs = [block.needs].flat();
    if (needs.length !== 1 || needs[0] !== 'plan') {
      problems.push(`${id} waits on ${needs.join(', ')}, not on the plan job alone`);
    }
    const own = toolchains(block);
    const builds = toolchains(workflow.jobs[build]);
    if (own.length !== 1 || !builds.includes(own[0])) {
      problems.push(`${id} sets up ${own.join(', ') || 'no toolchain action'}, not ${build}'s`);
    }
  }
  return problems;
}

test('each device\'s screenshots start with the builds, on its build\'s toolchain '
    + '(SCREENSHOT-004)', () => {
  const workflow = YAML.parse(read(WORKFLOW));
  assert.deepEqual(screenshotJobProblems(workflow), []);

  const late = structuredClone(workflow);
  late.jobs['screenshots-linux'].needs = ['plan', 'tests'];
  assert.deepEqual(screenshotJobProblems(late),
    ['screenshots-linux waits on plan, tests, not on the plan job alone']);

  const own = structuredClone(workflow);
  own.jobs['screenshots-macos'].steps = own.jobs['screenshots-macos'].steps
    .map((step) => (step.uses === './.github/actions/apple-toolchain'
      ? { ...step, uses: './.github/actions/linux-toolchain' } : step));
  assert.deepEqual(screenshotJobProblems(own),
    ["screenshots-macos sets up ./.github/actions/linux-toolchain, not build-macos's"]);
});

// Some lock files are written only on one platform: Podfile.lock by the pod
// install every job on the Apple toolchain runs, Gemfile.lock by a bundle
// install that is not frozen. The lockfiles job lays what each job hands in
// over the commit and publishes every lock file as one artifact. A job that
// writes one and hands nothing in, or that the merge does not wait for, drops
// it with every job green.
test('every job that writes a lock file feeds the one lockfiles artifact', () => {
  const { jobs } = YAML.parse(read(WORKFLOW));
  const handIn = (j) => (j.steps ?? []).find((s) => s.uses === './.github/actions/lockfiles');
  const writes = (j) => (j.steps ?? []).some((s) => s.uses === './.github/actions/apple-toolchain'
    || /\bbundle install\b/.test(s.run ?? ''));
  const writers = Object.keys(jobs).filter((id) => writes(jobs[id]));
  assert.ok(writers.includes('build-ios') && writers.includes('build-macos'), 'no job writing a lock file was found');
  for (const id of writers) {
    const step = handIn(jobs[id]);
    assert.ok(step, `${id} writes a lock file and does not hand it in`);
    assert.equal(step.if, 'success() || failure()',
      `${id} hands nothing in when its build fails, which is when a lock file is wanted`);
    if (jobs[id].strategy?.matrix) {
      assert.match(step.with?.name ?? '', /\$\{\{ matrix\./,
        `${id}'s legs hand in under one name, and the second upload fails`);
    }
  }
  const needs = [jobs.lockfiles.needs].flat();
  for (const [id, j] of Object.entries(jobs)) {
    if (handIn(j)) assert.ok(needs.includes(id), `the lockfiles merge does not wait for ${id}`);
  }
  assert.equal(jobs.lockfiles.if, '${{ !cancelled() }}',
    'the lockfiles job skips when a build fails, which is when a lock file is wanted');
});

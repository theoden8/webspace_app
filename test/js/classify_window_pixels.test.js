// The lifecycle tier's host classifier (integration-tests INTEG-011), run on
// frames shaped as `adb exec-out screencap` writes them. Its verdicts are held
// to test/fixtures/window_verdicts.tsv, which SurfaceDiagNative.classify is
// held to as well, so the two cannot drift apart.
const test = require('node:test');
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const ROOT = path.join(__dirname, '..', '..');
const SCRIPT = path.join(ROOT, 'scripts', 'classify_window_pixels.py');

const rows = fs.readFileSync(path.join(ROOT, 'test/fixtures/window_verdicts.tsv'), 'utf8')
  .split('\n')
  .filter((line) => line && !line.startsWith('#'))
  .map((line) => line.split('\t'));

function verdictsOf(cases) {
  const probe = [
    'import importlib.util, json, sys',
    'spec = importlib.util.spec_from_file_location("c", sys.argv[1])',
    'm = importlib.util.module_from_spec(spec)',
    'spec.loader.exec_module(m)',
    'cases = json.loads(sys.stdin.read())',
    'print(json.dumps([m.verdict_of(tuple(rgb), u) for rgb, u in cases]))',
  ].join('\n');
  const run = spawnSync('python3', ['-I', '-c', probe, SCRIPT], { input: JSON.stringify(cases), encoding: 'utf8' });
  assert.equal(run.status, 0, run.stderr);
  return JSON.parse(run.stdout);
}

const rgbOf = (hex) => [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16));

// A frame as screencap writes it on API 26+: width, height, format
// (RGBA_8888) and colorspace, then the pixels.
function frame(width, height, paint) {
  const out = Buffer.alloc(16 + width * height * 4);
  out.writeUInt32LE(width, 0);
  out.writeUInt32LE(height, 4);
  out.writeUInt32LE(1, 8);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const [r, g, b] = paint(x, y);
      const at = 16 + (y * width + x) * 4;
      out[at] = r;
      out[at + 1] = g;
      out[at + 2] = b;
      out[at + 3] = 255;
    }
  }
  return out;
}

function classify(bytes, ...args) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'frame-'));
  const file = path.join(dir, 'frame.raw');
  fs.writeFileSync(file, bytes);
  const run = spawnSync('python3', ['-I', SCRIPT, '--file', file, ...args], { encoding: 'utf8' });
  fs.rmSync(dir, { recursive: true });
  return { status: run.status, out: JSON.parse(run.stdout) };
}

test('INTEG-011: the host classifier gives every verdict window_verdicts.tsv names', () => {
  assert.ok(rows.length > 0);
  const got = verdictsOf(rows.map(([, dominant, uniform]) => [rgbOf(dominant), Number(uniform)]));
  assert.deepEqual(
    rows.map(([name], i) => `${name}: ${got[i]}`),
    rows.map(([name, , , verdict]) => `${name}: ${verdict}`),
  );
});

test('INTEG-011: a solid page frame is content of its own color, which --expect-dominant accepts', () => {
  const { status, out } = classify(frame(40, 80, () => [0x1a, 0x1a, 0x2e]), '--expect-dominant', '1a1a2e');
  assert.equal(status, 0);
  assert.deepEqual([out.verdict, out.dominant, out.uniform], ['content', '1a1a2e', 1]);
});

test('INTEG-011: a white frame is the blank, and a page color is refused as one', () => {
  assert.equal(classify(frame(40, 80, () => [255, 255, 255]), '--expect-blank').status, 0);
  assert.equal(classify(frame(40, 80, () => [255, 0, 255]), '--expect-blank').status, 3);
});

test('INTEG-011: a frame split between two colors is content, not a blank', () => {
  const { out } = classify(frame(40, 80, (x) => (x < 20 ? [255, 255, 255] : [0, 0, 0])));
  assert.equal(out.verdict, 'content');
  assert.ok(out.uniform < 0.98);
});

test('INTEG-011: a frame whose size its header does not explain is unreadable', () => {
  const bytes = frame(40, 80, () => [0, 0, 0]).subarray(0, 100);
  const { status, out } = classify(bytes);
  assert.equal(status, 2);
  assert.equal(out.status, 'unreadable');
});

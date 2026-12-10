// Gate: an iOS app CI builds names the iOS SDK App Store Connect requires
// (ITMS-90725), and the runner's Xcode is picked by that floor.
//
// The SDK is the one of the Xcode that builds; no file of the project names
// it, so scripts/apple_sdk.sh owns the floor and reads the built app's
// DTSDKName. No type spans the workflow, the toolchain action and the script,
// so this gate holds them to each other and plants an app below the floor
// (rung 5).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { read } = require('./helpers/source');

const SCRIPT = 'scripts/apple_sdk.sh';
const WORKFLOW = '.github/workflows/build-and-test.yml';
const TOOLCHAIN = '.github/actions/apple-toolchain/action.yml';
const REPO = path.resolve(__dirname, '..', '..');

const floor = (() => {
  const m = read(SCRIPT).match(/^ios_sdk_floor=(\d+)$/m);
  assert.ok(m, `${SCRIPT} names its floor as ios_sdk_floor=N`);
  return Number(m[1]);
})();

function appBuiltWith(sdkName) {
  const app = fs.mkdtempSync(path.join(os.tmpdir(), 'apple-sdk-')) + '/Runner.app';
  fs.mkdirSync(app);
  fs.writeFileSync(path.join(app, 'Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>DTSDKName</key><string>${sdkName}</string></dict></plist>
`);
  return app;
}

const check = (app) =>
  spawnSync('bash', [path.join(REPO, SCRIPT), 'check', app], { encoding: 'utf8' });

test('the floor is at least the iOS 27 SDK Apple requires from April 2027', () => {
  assert.ok(floor >= 27, `ios_sdk_floor=${floor}`);
});

test('an app built with the iOS 26.2 SDK is refused', () => {
  const r = check(appBuiltWith('iphoneos26.2'));
  assert.notEqual(r.status, 0, r.stdout);
  assert.match(r.stderr, /ITMS-90725/);
});

test('an app built with no SDK named is refused', () => {
  assert.notEqual(check(appBuiltWith('')).status, 0);
});

test('an app built at the floor passes', () => {
  const r = check(appBuiltWith(`iphoneos${floor}.0`));
  assert.equal(r.status, 0, r.stderr);
});

test('the Apple toolchain selects Xcode by the floor before anything builds', () => {
  const src = read(TOOLCHAIN);
  const select = src.indexOf(`bash ${SCRIPT} select`);
  assert.ok(select >= 0, `${TOOLCHAIN} no longer runs ${SCRIPT} select`);
  assert.ok(select < src.indexOf('brew install cocoapods'), 'Xcode is selected before CocoaPods runs');
});

test('the iOS build checks the app it built', () => {
  const src = read(WORKFLOW);
  const build = src.indexOf('fvm flutter build ipa');
  const checked = src.indexOf(`bash ${SCRIPT} check "$app"`);
  assert.ok(build >= 0 && checked > build, `${WORKFLOW} checks the IPA's app with ${SCRIPT}`);
});

test('every job on the Apple toolchain runs on the runner image with Xcode at the floor', () => {
  const src = read(WORKFLOW);
  const jobs = src.split(/\n(?= {2}[a-z][\w-]*:\n)/).filter((j) => j.includes('uses: ./.github/actions/apple-toolchain'));
  assert.ok(jobs.length > 0, `${WORKFLOW} has no job on the Apple toolchain`);
  for (const job of jobs) {
    const name = job.match(/^\s*([\w-]+):/)[1];
    const runsOn = (job.match(/^\s{4}runs-on:\s*(\S+)/m) || [])[1];
    assert.equal(runsOn, `xcode-${floor}`, `${name} runs on ${runsOn}; GitHub's image with Xcode ${floor} is xcode-${floor}`);
  }
});

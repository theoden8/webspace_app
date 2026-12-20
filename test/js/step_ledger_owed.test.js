// The steps the integration ledger lets through (INTEG-019): each entry of
// `StepLedger.owed` is a real engine's failure the model does not take yet.
// This list is where that debt only shrinks: a new entry fails until it is
// listed here, and a lifted one until its entry goes. Rung 5: a const map
// cannot say it may only lose keys.
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const FILE = path.join(__dirname, '..', '..', 'integration_test', 'helpers', 'step_ledger.dart');

// By step, why a real engine's failure there is still owed. Empty since
// 2026-12-20, when four integration runs on Android, Linux and macOS showed
// no undeclared failure and no call left unanswered.
const LEFT = {};

function owedSteps(source) {
  const m = source.match(/static const owed = <ActivationStep, String>\{([\s\S]*?)\};/);
  assert.ok(m, 'StepLedger.owed is a const map literal');
  return [...m[1].matchAll(/ActivationStep\.(\w+)\s*:/g)].map((x) => x[1]).sort();
}

test('INTEG-019: the ledger owes only the listed steps, and the list only shrinks', () => {
  const steps = owedSteps(fs.readFileSync(FILE, 'utf8'));
  assert.deepEqual(steps, Object.keys(LEFT).sort());
});

test('a planted owed step fails the gate', () => {
  const planted = 'static const owed = <ActivationStep, String>{\n    ActivationStep.navReply: \'x\',\n  };';
  assert.notDeepEqual(owedSteps(planted), Object.keys(LEFT).sort());
});

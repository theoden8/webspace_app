import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/activation_step.dart';

/// The platform calls the step tables wait on, as a real engine answers them
/// (INTEG-019). Each call is printed as it is issued and as it ends, one
/// `step-call` line each naming only the platform, the step and the outcome,
/// since the lines reach public CI logs. When the file ends, a call the
/// platform failed with what no step's refused arm declares is printed as
/// `step-call-undeclared`, and a call still out as `step-call-open`: a reply
/// that never came. Either fails the file unless its step is in [owed].
abstract final class StepLedger {
  /// The steps a real engine is known to fail undeclared or leave unanswered,
  /// each with what would lift it: a refused arm with its fake, or the reply
  /// the platform owes. Only shrinks (`test/js/step_ledger_owed.test.js`).
  static const owed = <ActivationStep, String>{};

  static void follow() {
    final platform = Platform.operatingSystem;
    final tally = StepTally();
    StepCalls.sink = (step, {required end}) {
      debugPrint('step-call\t$platform\t${step.name}\t${end.name}');
      tally.add(step, end: end);
    };
    tearDownAll(() {
      StepCalls.sink = null;
      final findings = tally.findings();
      for (final f in findings) {
        debugPrint('${f.line}\t$platform\t${f.step.name}\t${f.count}');
      }
      final unowed = [
        for (final f in findings)
          if (!owed.containsKey(f.step)) '${f.line} ${f.step.name}',
      ];
      if (unowed.isNotEmpty) {
        fail('INTEG-019: ${unowed.join(', ')} on $platform');
      }
    });
  }
}

/// What one ledger line at the file's end reports: a step and how many of
/// its calls failed undeclared or are still out.
typedef StepFinding = ({String line, ActivationStep step, int count});

/// The count behind the ledger's end: calls still out, and calls failed with
/// what no arm declares, per step.
final class StepTally {
  final _out = <ActivationStep, int>{};
  final _undeclared = <ActivationStep, int>{};

  void add(ActivationStep step, {required CallEnd end}) {
    _out[step] = (_out[step] ?? 0) + switch (end) {
      CallEnd.issued => 1,
      CallEnd.returned || CallEnd.refused || CallEnd.failed => -1,
    };
    if (end == CallEnd.failed) {
      _undeclared[step] = (_undeclared[step] ?? 0) + 1;
    }
  }

  List<StepFinding> findings() => [
        for (final MapEntry(key: step, value: n) in _undeclared.entries)
          (line: 'step-call-undeclared', step: step, count: n),
        for (final MapEntry(key: step, value: n) in _out.entries)
          if (n > 0) (line: 'step-call-open', step: step, count: n),
      ];
}

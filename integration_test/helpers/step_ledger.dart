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
/// that never came. Neither fails the file yet; the runs these lines come
/// from decide which failures become refused arms before they do.
abstract final class StepLedger {
  static void follow() {
    final platform = Platform.operatingSystem;
    final out = <ActivationStep, int>{};
    final undeclared = <ActivationStep, int>{};
    StepCalls.sink = (step, {required end}) {
      debugPrint('step-call\t$platform\t${step.name}\t${end.name}');
      out[step] = (out[step] ?? 0) + switch (end) {
        CallEnd.issued => 1,
        CallEnd.returned || CallEnd.refused || CallEnd.failed => -1,
      };
      if (end == CallEnd.failed) undeclared[step] = (undeclared[step] ?? 0) + 1;
    };
    tearDownAll(() {
      StepCalls.sink = null;
      for (final MapEntry(key: step, value: n) in undeclared.entries) {
        debugPrint('step-call-undeclared\t$platform\t${step.name}\t$n');
      }
      for (final MapEntry(key: step, value: n) in out.entries) {
        if (n > 0) debugPrint('step-call-open\t$platform\t${step.name}\t$n');
      }
    });
  }
}

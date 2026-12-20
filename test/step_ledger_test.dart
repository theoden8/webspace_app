import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/activation_step.dart';

import '../integration_test/helpers/step_ledger.dart';

void main() {
  group('INTEG-019: the ledger fails a file on what the model does not take', () {
    test('a call answered or refused leaves nothing', () {
      final tally = StepTally()
        ..add(ActivationStep.navReply, end: CallEnd.issued)
        ..add(ActivationStep.navReply, end: CallEnd.returned)
        ..add(ActivationStep.htmlReply, end: CallEnd.issued)
        ..add(ActivationStep.htmlReply, end: CallEnd.refused);
      expect(tally.findings(), isEmpty);
    });

    test('a call failed with what no arm declares is a finding', () {
      final tally = StepTally()
        ..add(ActivationStep.navReply, end: CallEnd.issued)
        ..add(ActivationStep.navReply, end: CallEnd.failed);
      expect(tally.findings(), [
        (line: 'step-call-undeclared', step: ActivationStep.navReply, count: 1),
      ]);
    });

    test('a call never answered is a finding', () {
      final tally = StepTally()
        ..add(ActivationStep.contReply, end: CallEnd.issued)
        ..add(ActivationStep.contReply, end: CallEnd.issued)
        ..add(ActivationStep.contReply, end: CallEnd.returned);
      expect(tally.findings(), [
        (line: 'step-call-open', step: ActivationStep.contReply, count: 1),
      ]);
    });

    test('no step is owed', () {
      expect(StepLedger.owed, isEmpty);
    });
  });
}

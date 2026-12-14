// A toast goes after its duration, an action or none (Flutter keeps a
// SnackBar with an action until it is dismissed unless told otherwise).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/l10n/runtime/arb_messages.dart';
import 'package:webspace/widgets/toast.dart';

import 'helpers/localized.dart';

void main() {
  for (final withAction in [false, true]) {
    testWidgets('a toast ${withAction ? 'with' : 'without'} an action goes '
        'after its duration', (tester) async {
      await pumpLocalized(tester,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ScaffoldMessenger.of(context).toast(
                  Localized.verbatim('Moved to Mail'),
                  action: withAction
                      ? SnackBarAction(label: 'Switch', onPressed: () {})
                      : null,
                ),
                child: const Text('go'),
              ),
            ),
          ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Moved to Mail'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Moved to Mail'), findsNothing);
    });
  }
}

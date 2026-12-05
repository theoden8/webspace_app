// The fork calls the model awaits, printed for the flutter_inappwebview
// fork's verify/ to hold to its handlers (formal_model/platform_contract.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/activation_step.dart';

import 'formal_model/models.dart';
import 'formal_model/platform_contract.dart';

List<List<String>> _rows(String tsv) => [
  for (final line in tsv.split('\n'))
    if (line.isNotEmpty && !line.startsWith('#')) line.split('\t'),
];

String _printed({
  Map<PlatformCall, List<ForkCall>>? forks,
  Iterable<ActivationStep> awaiting = ActivationStep.values,
}) => platformContract(
  forks: forks ?? declaredForks,
  awaiting: awaiting,
  steps: tableSteps,
);

void main() {
  test('every fork call the model awaits is a row, with the refusals its steps take', () {
    final rows = _rows(_printed());
    expect({for (final r in rows) r.first}, {for (final c in declaredForks.keys) c.name});
    expect(rows.where((r) => r.first == 'cookieSet'), [
      [
        'cookieSet',
        'com.pichillilorenzo/flutter_inappwebview_cookiemanager',
        'setCookie',
        'CookieJarFailure',
        'android,ios,macos,linux',
      ],
    ]);
    expect(rows.where((r) => r.first == 'cookiesGetAll').map((r) => (r[2], r[4])), [
      ('getAllCookies', 'ios,macos'),
      ('getCookies', 'android,linux'),
    ]);
    expect(rows.singleWhere((r) => r.first == 'headlessClose')[3], 'HeadlessCloseFailure');
    expect(rows.singleWhere((r) => r.first == 'webViewPause')[4], 'ios');
  });

  test('a fork mapping no step awaits is refused', () {
    expect(
      () => _printed(awaiting: [
        for (final s in ActivationStep.values)
          if (!s.calls.contains(PlatformCall.cookieSet)) s,
      ]),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('cookieSet'))),
    );
  });

  test('a call crossing the fork twice on one platform is refused', () {
    const twice = (
      channel: 'com.pichillilorenzo/flutter_inappwebview_cookiemanager',
      methods: ['getCookies'],
      on: {ForkPlatform.ios},
    );
    expect(
      () => _printed(forks: {
        ...declaredForks,
        PlatformCall.cookiesGetAll: [...PlatformCall.cookiesGetAll.fork, twice],
      }),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('twice'))),
    );
  });
}

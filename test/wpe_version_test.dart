import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/wpe_version.dart';

void main() {
  test('WPE 2.54.0 and 2.54.1 read disableAnimations inverted (A11Y-011)', () {
    for (final version in ['2.54.0', '2.54.1']) {
      expect(wpeInvertsDisableAnimations(version), isTrue, reason: version);
      expect(wpeDisableAnimations(reduced: true, version: version), isFalse,
          reason: version);
      expect(wpeDisableAnimations(reduced: false, version: version), isTrue,
          reason: version);
    }
  });

  test('every other WPE, or one that said nothing, reads it as sent (A11Y-011)',
      () {
    for (final version in [
      '2.52.0',
      '2.52.3',
      '2.54.2',
      '2.56.0',
      '2.54',
      null,
      '',
      'two.fifty-four',
    ]) {
      expect(wpeInvertsDisableAnimations(version), isFalse, reason: version);
      expect(wpeDisableAnimations(reduced: true, version: version), isTrue,
          reason: version);
      expect(wpeDisableAnimations(reduced: false, version: version), isFalse,
          reason: version);
    }
  });

  test('PLATFORM-015 the web process confinement the app logs', () {
    expect(WebProcessConfinement.of(const {}), WebProcessConfinement.bubblewrap);
    expect(
        WebProcessConfinement.of(const {
          'WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS': '1',
          'WEBSPACE_WEB_PROCESS_CONFINE': '/app/lib/webspace-confine',
        }),
        WebProcessConfinement.landlock,
        reason: "the AppImage where bwrap cannot start");
    expect(
        WebProcessConfinement.of(const {
          'SNAP': '/snap/webspace-app/1',
          'WEBSPACE_WEB_PROCESS_CONFINE': '/snap/webspace-app/1/opt/webspace/lib/webspace-confine',
        }),
        WebProcessConfinement.landlock,
        reason: 'the snap, where WebKit never starts bubblewrap');
    expect(WebProcessConfinement.of(const {'SNAP': '/snap/x/1'}),
        WebProcessConfinement.none);
    expect(
        WebProcessConfinement.of(
            const {'WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS': '1'}),
        WebProcessConfinement.none);
    expect(
        WebProcessConfinement.of(
            const {'WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS': '0'}),
        WebProcessConfinement.bubblewrap);
  });
}

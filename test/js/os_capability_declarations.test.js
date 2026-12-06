// Guard on what the app asks the OS for at all (LOC-REACH-004).
//
// The strongest per-site control is not a shim or a native callback: it is
// never holding the capability. A permission the app does not declare cannot
// leak through a bug, because the OS refuses before any of our code runs.
// Location on macOS is the worked example -- no usage description, no
// personal-information entitlement -- so CoreLocation is refused under the App
// Sandbox whatever the app asks for.
//
// These sets are therefore a security surface, not configuration. Widening one
// means a capability that was previously impossible becomes merely gated, so
// it has to be a deliberate edit here rather than a line quietly added to a
// manifest.
//
// The microphone was that example until MIC-015 traded it: the app now holds
// the recording capability and pays for it with the containment contract
// (MIC-014) rather than with the OS's refusal. The three assertions below
// still pin it, in the other direction -- a declaration the app relies on
// must not be dropped by accident either.

const test = require('node:test');
const assert = require('node:assert/strict');
const { read } = require('./helpers/source');

const uniqueSorted = (xs) => [...new Set(xs)].sort();

test('Android declares exactly the permissions it needs', () => {
  const manifest = read('android/app/src/main/AndroidManifest.xml');
  const declared = uniqueSorted(
    [...manifest.matchAll(/<uses-permission[^>]*android:name="(android\.permission\.[A-Z_]+)"/g)]
      .map((m) => m[1]));
  // A component's android:permission guards it from callers; the app holds
  // nothing by it. Only the system binds the home widgets' list service
  // (HSW-001).
  assert.deepEqual(uniqueSorted(
    [...manifest.matchAll(/android:permission="(android\.permission\.[A-Z_]+)"/g)]
      .map((m) => m[1])), ['android.permission.BIND_REMOTEVIEWS']);
  assert.deepEqual(declared, [
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.CAMERA',
    'android.permission.CREDENTIAL_MANAGER_QUERY_CANDIDATE_CREDENTIALS',
    'android.permission.CREDENTIAL_MANAGER_SET_ORIGIN',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK',
    'android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION',
    'android.permission.INTERNET',
    'android.permission.MODIFY_AUDIO_SETTINGS',
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.RECORD_AUDIO',
  ]);
  // Held for the per-site real-microphone grant (MIC-015), and requested only
  // while resolving a grant the user already allowed for a site on screen.
  assert.ok(declared.includes('android.permission.RECORD_AUDIO'));
  // Its companion: Chromium's AudioManagerAndroid.setCommunicationDevice
  // returns false without it, so MakeLowLatencyInputStream yields no stream
  // and an allowed site's getUserMedia fails with NotReadableError. Normal
  // protection level, so it opens no OS capability by itself.
  assert.ok(declared.includes('android.permission.MODIFY_AUDIO_SETTINGS'));
  // Held for the per-site real screen share (SHARE-018): Android runs a
  // projection only in a mediaProjection foreground service, and every share
  // still starts with Android's own capture prompt.
  assert.ok(declared.includes('android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION'));
  // Held for passkeys (PASSKEY-002): what lets the app name a page's origin
  // to Credential Manager. Normal protection level, so it opens no OS
  // capability by itself; every provider decides whether to trust the app
  // with an origin, and the app only asserts one for the calling frame
  // (PASSKEY-004).
  assert.ok(declared.includes('android.permission.CREDENTIAL_MANAGER_SET_ORIGIN'));
  // Held for the captive portal verdict (TLS-012): ConnectivityManager says
  // whether a sign-in page holds the network back, so its certificate is not
  // put to the user as one to trust. Normal protection level, read-only.
  assert.ok(declared.includes('android.permission.ACCESS_NETWORK_STATE'));
});

test('iOS declares exactly the usage descriptions it needs', () => {
  const declared = uniqueSorted(
    read('ios/Runner/Info.plist').match(/NS\w+UsageDescription/g) ?? []);
  assert.deepEqual(declared, [
    'NSCameraUsageDescription',
    'NSLocationWhenInUseUsageDescription',
    'NSMicrophoneUsageDescription',
    'NSPhotoLibraryUsageDescription',
  ]);
});

test('macOS holds no location capability at all', () => {
  // Same WebKit as iOS, different posture: macOS has no live mode and no
  // picker button (CurrentLocationService.isSupported is Android || iOS), so
  // it declares nothing for location. Under App Sandbox, CoreLocation without
  // com.apple.security.personal-information.location is refused by the OS.
  // That makes location on macOS impossible by construction rather than gated,
  // and this test is what keeps it that way.
  const info = read('macos/Runner/Info.plist');
  assert.deepEqual(uniqueSorted(info.match(/NS\w+UsageDescription/g) ?? []),
    ['NSCameraUsageDescription', 'NSMicrophoneUsageDescription']);

  for (const rel of ['macos/Runner/DebugProfile.entitlements',
                     'macos/Runner/Release.entitlements']) {
    const keys = uniqueSorted(
      (read(rel).match(/<key>([^<]*)<\/key>/g) ?? [])
        .map((k) => k.replace(/<\/?key>/g, '')));
    assert.ok(keys.includes('com.apple.security.app-sandbox'),
      `${rel} must stay sandboxed`);
    for (const forbidden of [
      'com.apple.security.personal-information.location',
    ]) {
      assert.ok(!keys.includes(forbidden), `${rel} must not declare ${forbidden}`);
    }
    // Required, not forbidden, since MIC-015: WebKit cannot start a capture
    // for an allowed site without it under the App Sandbox.
    assert.ok(keys.includes('com.apple.security.device.audio-input'),
      `${rel} must declare com.apple.security.device.audio-input`);
  }
});

/** The keys an entitlements plist declares. */
const entitlementKeys = (plist) => uniqueSorted(
  (plist.match(/<key>([^<]*)<\/key>/g) ?? []).map((k) => k.replace(/<\/?key>/g, '')));

// Apple grants the browser passkey entitlement as a managed capability; a
// signature that names it with no profile carrying it does not launch, and the
// CI artifact is ad-hoc signed (docs/releasing-macos.md).
const BROWSER_PASSKEYS = 'com.apple.developer.web-browser.public-key-credential';

test('PASSKEY-014: no committed entitlements name the browser passkey entitlement', () => {
  for (const rel of ['ios/Runner/Runner.entitlements',
                     'macos/Runner/DebugProfile.entitlements',
                     'macos/Runner/Release.entitlements']) {
    assert.ok(!entitlementKeys(read(rel)).includes(BROWSER_PASSKEYS),
      `${rel} names ${BROWSER_PASSKEYS}, which Apple has not granted the team`);
  }
  // Planted: the key as a signed build would carry it is read.
  assert.ok(entitlementKeys(`<dict>\n\t<key>${BROWSER_PASSKEYS}</key>\n\t<true/>\n</dict>`)
    .includes(BROWSER_PASSKEYS));
});

test('the platform location service is offered only where a fix is declared', () => {
  // isSupported must not name a platform whose manifest declares nothing for
  // location: that would put a "use current location" button in front of a
  // permission the app cannot hold.
  const src = read('lib/services/current_location_service.dart');
  const match = src.match(/static bool get isSupported =>[\s\S]*?;/);
  assert.ok(match, 'isSupported must stay a single readable expression');
  assert.ok(!/Platform\.isMacOS/.test(match[0]),
    'macOS declares no location usage description or entitlement');
  assert.ok(!/Platform\.isLinux|Platform\.isWindows/.test(match[0]));
});

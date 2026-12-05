import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/background_wake_engine.dart';
import 'package:webspace/services/container_native.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/headless_site_check.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/runtime_vars.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_headless.dart';

import 'formal_model/models.dart';
import 'helpers/host_hooks.dart';
import 'helpers/refusing_webview.dart';

/// What the app made of a fork call's failure: the path it took, and for a
/// refusal the failure it threw.
typedef Observed = ({ForkError onError, Type? failure});

final _refusal = PlatformException(code: 'refused', message: 'the platform refused');

/// Each channel [call]'s fork crossings name, answering every method with
/// the platform's refusal.
void _refuseChannels(PlatformCall call) {
  for (final crossing in call.fork!.crossings) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(crossing.channel), (_) async => throw _refusal);
  }
}

PlatformWebViewController _over(RefusingWebView native) => PlatformWebViewController(
  native,
  pauseHack: PauseTimersHackState(),
  settings: inapp.InAppWebViewSettings(),
  loadsAfter: Future<void>.value(),
  refuses: (_) => false,
  navigationHeaders: const {},
);

/// A webview call over a native view that refuses it: the call completes,
/// having asked the view [asks].
Future<Observed> _absorbedByView(
  Future<Object?> Function(PlatformWebViewController view) call, {
  required Symbol asks,
}) async {
  final native = RefusingWebView();
  await call(_over(native));
  expect(native.asked, [asks]);
  return (onError: ForkError.absorbed, failure: null);
}

/// [call], whose refusal the app throws as a failure.
Future<Observed> _thrown(Future<Object?> Function() call) async {
  try {
    await call();
  } on CookieJarFailure catch (e) {
    return (onError: ForkError.refused, failure: e.runtimeType);
  } on HeadlessCloseFailure catch (e) {
    return (onError: ForkError.refused, failure: e.runtimeType);
  } on ProxyRefused {
    return (onError: ForkError.reported, failure: null);
  }
  fail('the refusal reached no failure');
}

/// Drives the app's wrapper of [call] with the fork's refusal; null for a
/// call answered above the fork. The proxy rule's [ProxyRefused] is caught
/// by the step that awaits it (`nestedApplyReply`, `wakeApplyReply`), which
/// the walks drive with their `Fault.proxy`.
Future<Observed>? _drive(PlatformCall call) => switch (call) {
  PlatformCall.webViewClearCache => _absorbedByView((v) => v.clearCache(), asks: #clearCache),
  PlatformCall.webViewSaveState => _absorbedByView((v) => v.saveState(), asks: #saveState),
  PlatformCall.webViewPause => _absorbedByView((v) => v.pause(), asks: #pauseTimers),
  PlatformCall.webViewResume => _absorbedByView((v) => v.resume(), asks: #resumeTimers),
  PlatformCall.webViewEvaluateJavascript =>
    _absorbedByView((v) => v.evaluateJavascript('1'), asks: #evaluateJavascript),
  PlatformCall.cookiesGetAll =>
    _thrown(() => CookieManager().getAllCookies(candidateUrls: [Uri.parse('https://a.example/')])),
  PlatformCall.cookieSet =>
    _thrown(() => CookieManager().setCookie(url: Uri.parse('https://a.example/'), name: 'n', value: 'v')),
  PlatformCall.cookiesDeleteAll => _thrown(() => CookieManager().deleteAllCookies()),
  PlatformCall.containerDelete => () async {
    expect(await ContainerNative.instance.deleteContainer(ContainerKey.ofSite(SiteId('a'))), isFalse);
    return (onError: ForkError.absorbed, failure: null);
  }(),
  PlatformCall.proxyOverride => _thrown(() => ProxyManager().setProxySettings(
    UserProxySettings(type: ProxyType.HTTP, address: 'proxy.example:8080'),
    siteId: SiteId('a'),
    occupant: (use: RouteUse.webview, site: SiteId('a')),
  )),
  PlatformCall.headlessOpen => () async {
    final site = WebViewModel(initUrl: 'https://example.com/');
    final (check, skip) = await HeadlessSiteChecks.openHeadlessCheck(site.headlessCheckConfig(
      inertHostHooks(vars: RuntimeVars.ofSet({}, checked: {site.siteId})),
    ));
    expect(check, isNull);
    expect(skip, WakeSkip.headlessFailed);
    return (onError: ForkError.reported, failure: null);
  }(),
  PlatformCall.headlessClose => _thrown(() => HeadlessSiteCheck.over(
    RefusingHeadless(),
    controller: RefusingWebView(),
    settings: inapp.InAppWebViewSettings(),
  ).dispose()),
  PlatformCall.cookiesGet ||
  PlatformCall.cookieDelete ||
  PlatformCall.cookiesDeleteAllForUrl ||
  PlatformCall.cookieStoreLoad ||
  PlatformCall.cookieStoreSave ||
  PlatformCall.cookieStoreRemoveOrphans ||
  PlatformCall.containerIsSupported ||
  PlatformCall.containerGetOrCreate ||
  PlatformCall.containerClearData ||
  PlatformCall.containerList ||
  PlatformCall.navStateSave ||
  PlatformCall.navStateLoad ||
  PlatformCall.navStateRemove ||
  PlatformCall.navStateTake ||
  PlatformCall.navStateRemoveForSite ||
  PlatformCall.navStateRemoveOrphans ||
  PlatformCall.navStateSiteIds ||
  PlatformCall.htmlImportRead ||
  PlatformCall.webspaceSave ||
  PlatformCall.routerSetRoutes ||
  PlatformCall.nestedScreen ||
  PlatformCall.wakeSettle ||
  PlatformCall.dnsFetch ||
  PlatformCall.connectivity ||
  PlatformCall.archiveSave ||
  PlatformCall.archiveSeal ||
  PlatformCall.siteSetCommit ||
  PlatformCall.frame => null,
};

/// Every call the model awaits across the fork takes the fork's failure as
/// its `Fork.onError` declares, which `platform_contract.tsv` prints for the
/// fork's verify/: absorbed by the wrapper, reported as a value a step reads,
/// or refused with the failure its steps' `Refused` arm takes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final refusedWith = <PlatformCall, Type>{
    for (final step in tableSteps)
      if (step.refused case Refused(:final refusal))
        for (final call in step.name.calls) call: refusal.failure,
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AndroidInAppWebViewPlatform.registerWith();
    GlobalOutboundProxy.setInMemory(UserProxySettings(type: ProxyType.DEFAULT));
    await PlatformInfo.initialize();
    debugPerInstanceLifecycleCall = PerInstanceLifecycleCall.timers;
    ProxyManager.pinBindingForTest(ProxyBinding.processWide);
  });
  tearDown(() {
    debugPerInstanceLifecycleCall = null;
    ProxyManager.pinBindingForTest(null);
    ProcessRoute.instance.release((use: RouteUse.webview, site: SiteId('a')));
  });

  for (final call in PlatformCall.values) {
    if (call.fork case final fork?) {
      test('${call.name}: the fork\'s refusal is ${fork.onError.name}', () async {
        _refuseChannels(call);
        expect(await _drive(call), (onError: fork.onError, failure: refusedWith[call]));
      });
    } else {
      test('${call.name} is answered above the fork', () => expect(_drive(call), isNull));
    }
  }
}

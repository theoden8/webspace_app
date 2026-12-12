import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/settings/site_navigation.dart';
import 'package:webspace/app.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/screens/webspace_page.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/experimental_features_service.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/webspace_group_tile.dart';

import 'fake_platform_controller.dart';
import 'package:webspace/services/launch_context.dart';
import 'fake_path_provider.dart';

/// The documents directory the faked platform reports, one path per test
/// file, since a store the app keeps across tests (SiteIconStore) holds on
/// to it. Each test starts it empty, as it does prefs and secure storage, and
/// removes it when done.
final Directory _documents = Directory.systemTemp.createTempSync(
  'webspace_real_app_',
);

void _freshDocuments() {
  void remove() {
    if (_documents.existsSync()) _documents.deleteSync(recursive: true);
  }

  remove();
  _documents.createSync(recursive: true);
  addTearDown(remove);
}

/// The shipped `WebSpaceApp`, pumped in a widget test: page state, drawer,
/// app bar and sheets are the real ones, started from [sites], [webspaces]
/// and [secureStorage] the way a cold start reads them from disk. Only the
/// platform is faked: the webview draws nothing, and a page acts through the
/// callbacks the platform would call ([tapLink]).
///
/// The models the app runs are decoded from the stored JSON, so they are not
/// [sites]; read them back with [appSite]. [launchedByNotificationFor] is the
/// siteId of a notification the platform reports the app was launched by.
Future<void> pumpRealApp(
  WidgetTester tester, {
  required List<WebViewModel> sites,
  List<Webspace> webspaces = const [],
  Map<String, Object> prefs = const {},
  Map<String, String> secureStorage = const {},
  String? launchedByNotificationFor,
}) async {
  await prepareRealApp(
    tester,
    sites: sites,
    webspaces: webspaces,
    prefs: prefs,
    secureStorage: secureStorage,
    launchedByNotificationFor: launchedByNotificationFor,
  );
  await tester.pumpWidget(const WebSpaceApp(launch: ProcessLaunch.user));
  await settleRealApp(tester);
}

/// What [pumpRealApp] sets up before it pumps the app: the disk a cold start
/// reads and the faked platform.
Future<void> prepareRealApp(
  WidgetTester tester, {
  required List<WebViewModel> sites,
  List<Webspace> webspaces = const [],
  Map<String, Object> prefs = const {},
  Map<String, String> secureStorage = const {},
  String? launchedByNotificationFor,
}) async {
  SharedPreferences.setMockInitialValues({
    'webViewModels': [for (final s in sites) jsonEncode(s.toJson())],
    'webspaces': [
      jsonEncode(Webspace.all().toJson()),
      for (final w in webspaces) jsonEncode(w.toJson()),
    ],
    'selectedWebspaceId': WebspaceId.all,
    'currentIndex': 10000,
    // A test that names no navigation runs with the least of either on
    // screen: the site strip behind its button, as near as there is to the
    // tab button alone an earlier build started with, and the legacy
    // drawer kept; one that sets an earlier build's strip prefs is read as
    // the upgrade reads them. The arrow tab's one-time message is taken as
    // seen.
    if (!prefs.containsKey('siteNavigation') &&
        !siteNavigationLegacyKeys.any(prefs.containsKey)) ...{
      'siteNavigation': 'strip',
      'siteStripHidden': true,
    },
    'sidebarArrowDragHintShown': true,
    ...prefs,
  });
  FlutterSecureStorage.setMockInitialValues({...secureStorage});
  webViewCalls.clear();
  webViewSettingsWrites.clear();
  webViewCanGoBack = false;
  webViewTitle = null;
  webViewUserScripts.clear();
  webViewLoads.clear();
  webViewJsHandlers.clear();
  _freshDocuments();
  useFakePathProvider(_documents);
  PackageInfo.setMockInitialValues(
    appName: 'WebSpace',
    packageName: 'org.codeberg.theoden8.webspace',
    version: '9.9.9',
    buildNumber: '42',
    buildSignature: '',
    installerStore: null,
  );
  AndroidInAppWebViewPlatform.registerWith();
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dexterous.com/flutter/local_notifications'),
    (call) async => switch (call.method) {
      'initialize' => true,
      'getNotificationAppLaunchDetails' => {
        'notificationLaunchedApp': launchedByNotificationFor != null,
        if (launchedByNotificationFor != null)
          'notificationResponse': {
            'notificationId': 1,
            'notificationResponseType': 0,
            'payload': jsonEncode({'siteId': launchedByNotificationFor}),
          },
      },
      _ => null,
    },
  );
  messenger.setMockMethodCallHandler(
    SystemChannels.platform_views,
    (call) async => call.method == 'create' ? 0 : null,
  );
  await DeveloperModeService.instance.initialize();
  await ExperimentalFeaturesService.instance.initialize();
}

/// Startup and site activation do real I/O, which a fake-async pump alone
/// never lets finish.
Future<void> settleRealApp(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The app's own model of the site named [name].
WebViewModel appSite(String name) =>
    debugWebViewModels!.singleWhere((m) => m.name == name);

/// Pick a webspace on the start screen.
Future<void> openWebspace(WidgetTester tester, {required String name}) async {
  final entry = find.descendant(
    of: find.byType(WebspaceGroupTile).evaluate().isNotEmpty
        ? find.byType(WebspaceGroupTile)
        : find.byType(ListTile),
    matching: find.text(name),
  );
  await tester.tap(entry.first);
  await settleRealApp(tester);
}

/// Open a site from the library, or the drawer when a site is on screen.
Future<void> openSiteFromDrawer(
  WidgetTester tester, {
  required String name,
}) async {
  final menu = find.byTooltip('Open navigation menu');
  final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
  if (!scaffold.isDrawerOpen && menu.evaluate().isNotEmpty) {
    await tester.tap(menu);
    await settleRealApp(tester);
  }
  await tester.tap(find.text(name).last);
  await settleRealApp(tester);
}

/// Back to the webspaces from the drawer's or the sidebar's logo, opening
/// the drawer first when it is shut.
Future<void> backToWebspacesFromDrawer(WidgetTester tester) async {
  final logo = find.byKey(const Key('drawer_back_to_webspaces'));
  final menu = find.byTooltip('Open navigation menu');
  if (logo.evaluate().isEmpty && menu.evaluate().isNotEmpty) {
    await tester.tap(menu);
    await settleRealApp(tester);
  }
  await tester.tap(logo.last);
  await settleRealApp(tester);
}

Future<void> openTabsSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Tabs'));
  await settleRealApp(tester);
}

/// A tap on a link to [url] in the page on screen, as the platform reports
/// it: a main-frame navigation with a user gesture.
Future<void> tapLink(WidgetTester tester, {required String url}) async {
  await pageNavigates(tester, url: url, hop: PageHop.tap);
}

/// How the page on screen asks to go somewhere.
enum PageHop {
  /// The user taps a link.
  tap,

  /// A script sends the page on, with no tap: on Linux, by activating a link,
  /// since the plugin takes no other navigation as the page's own
  /// (NESTED-013).
  script,

  /// The page submits a form by POST.
  formPost,

  /// An embedded frame loads a page of its own.
  frame,
}

/// The page on screen asking to go to [url] by [hop], as the platform
/// reports it, and what the webview was told. Android and Linux read the
/// gesture from `hasGesture`, Apple hosts from the navigation type, so both
/// are set or a tap reads as script-driven on a macOS runner.
Future<inapp.NavigationActionPolicy?> pageNavigates(
  WidgetTester tester, {
  required String url,
  required PageHop hop,
}) async {
  final views = find.byType(inapp.InAppWebView).evaluate().toList();
  expect(views, hasLength(1), reason: 'one page on screen to navigate in');
  final view = views.single.widget as inapp.InAppWebView;
  final controller = await _controllerOf(tester, view: view);
  final action = switch (hop) {
    PageHop.tap => inapp.NavigationAction(
        request: inapp.URLRequest(url: inapp.WebUri(url)),
        isForMainFrame: true,
        hasGesture: true,
        navigationType: inapp.NavigationType.LINK_ACTIVATED,
      ),
    PageHop.script => inapp.NavigationAction(
        request: inapp.URLRequest(url: inapp.WebUri(url)),
        isForMainFrame: true,
        hasGesture: false,
        navigationType: hostIsLinux
            ? inapp.NavigationType.LINK_ACTIVATED
            : inapp.NavigationType.OTHER,
      ),
    PageHop.formPost => inapp.NavigationAction(
        request: inapp.URLRequest(url: inapp.WebUri(url), method: 'POST'),
        isForMainFrame: true,
        hasGesture: true,
        navigationType: inapp.NavigationType.FORM_SUBMITTED,
      ),
    PageHop.frame => inapp.NavigationAction(
        request: inapp.URLRequest(url: inapp.WebUri(url)),
        isForMainFrame: false,
        hasGesture: false,
        navigationType: inapp.NavigationType.OTHER,
      ),
  };
  final policy = await tester.runAsync(() async =>
      view.platform.params.shouldOverrideUrlLoading!(controller, action));
  await settleRealApp(tester);
  return policy;
}

/// The page on screen moving to [url] without a load, as the platform reports
/// a `history.pushState`/`replaceState`: many pages do it as the user types.
Future<void> pageHistoryChanged(
  WidgetTester tester, {
  required String url,
}) async {
  final views = find.byType(inapp.InAppWebView).evaluate().toList();
  expect(views, hasLength(1), reason: 'one page on screen');
  final view = views.single.widget as inapp.InAppWebView;
  final controller = await _controllerOf(tester, view: view);
  await tester.runAsync(() async {
    view.platform.params.onUpdateVisitedHistory!(
      controller,
      inapp.WebUri(url),
      false,
    );
  });
}

/// The page on screen moving on to [url], leaving the one before it in its
/// history, with no navigation the app is asked about (a same-site link the
/// page follows, or a `pushState`).
Future<void> pageMovesTo(WidgetTester tester, {required String url}) async {
  final views = find.byType(inapp.InAppWebView).evaluate().toList();
  expect(views, hasLength(1), reason: 'one page on screen');
  final controller = await _controllerOf(tester,
      view: views.single.widget as inapp.InAppWebView);
  controller.pages.add(url);
}

/// Hand every webview the app has built a controller, as the platform does
/// once a webview exists. The page treats a site without one as still
/// loading, so Back, for one, is not spent on its tabs until this runs.
Future<void> attachWebViews(WidgetTester tester) async {
  for (final e in find.byType(inapp.InAppWebView).evaluate()) {
    await _controllerOf(tester, view: e.widget as inapp.InAppWebView);
  }
  await settleRealApp(tester);
}

/// The controller the platform handed [view], which every callback of that
/// view is passed; reported first if it was not yet.
Future<inapp.InAppWebViewController> webViewControllerOf(
  WidgetTester tester, {
  required inapp.InAppWebView view,
}) =>
    _controllerOf(tester, view: view);

/// [view]'s controller, created and reported the first time it is asked
/// for: the platform reports a view created before any other callback, and
/// passes every callback that view's own controller.
Future<_FakeWebViewController> _controllerOf(
  WidgetTester tester, {
  required inapp.InAppWebView view,
}) async {
  if (_attached[view] case final known?) return known;
  final controller = _attached[view] =
      _FakeWebViewController(
          opens: '${view.platform.params.initialUrlRequest?.url}');
  await tester.runAsync(() async {
    view.platform.params.onWebViewCreated?.call(controller);
  });
  return controller;
}

final Map<inapp.InAppWebView, _FakeWebViewController> _attached =
    Map.identity();

/// The methods the app has called on its webviews' controllers since the app
/// was pumped, in order: `#reload` for a reload.
final List<Symbol> webViewCalls = [];

/// The JavaScript handlers each webview was given, by the address it was
/// built to open, then by handler name.
final Map<String, Map<String, inapp.JavaScriptHandlerFunction>>
    webViewJsHandlers = {};

/// The top document of the webview built to open [opens], at [url], calling
/// its [handler] with [args], as a page script's `callHandler` does.
Object? pageCallsHandler({
  required String opens,
  required String handler,
  required String url,
  List<Object?> args = const [],
}) {
  final callback = webViewJsHandlers[opens]?[handler];
  if (callback == null) {
    throw StateError('no "$handler" handler on the webview for $opens');
  }
  return callback(inapp.JavaScriptHandlerFunctionData(
    args: args,
    isMainFrame: true,
    origin: inapp.WebUri(url),
    requestUrl: inapp.WebUri(url),
  ));
}

/// Each `loadUrl` the app has sent a webview since the app was pumped.
final List<inapp.URLRequest> webViewLoads = [];

/// What every webview's `canGoBack` answers; false unless a test sets it.
bool webViewCanGoBack = false;

/// What every webview's `getTitle` answers; none unless a test sets it.
String? webViewTitle;

/// The user scripts each webview was handed after it was built, in order,
/// by the address it was built to open.
final Map<String, List<inapp.UserScript>> webViewUserScripts = {};

/// Each `setSettings` since the app was pumped, with what ran on the
/// process-wide proxy rule as it was sent.
final List<({inapp.InAppWebViewSettings settings, Set<RouteOccupant> onRule})>
    webViewSettingsWrites = [];

/// The system back gesture, as Android delivers it to the app.
Future<void> pressBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settleRealApp(tester);
}

/// A webview with no page in it: nothing to go back ([webViewCanGoBack]
/// aside) or forward to, nothing loading, and every other call answered with
/// nothing.
class _FakeWebViewController implements inapp.InAppWebViewController {
  _FakeWebViewController({required this.opens});

  /// The address its view was built to open.
  final String opens;

  /// The pages it has shown, oldest first; the last is on screen.
  late final List<String> pages = [opens];

  @override
  final inapp.PlatformInAppWebViewController platform =
      FakePlatformController();

  @override
  Future<bool> canGoBack() async {
    webViewCalls.add(#canGoBack);
    return webViewCanGoBack;
  }

  @override
  Future<bool> canGoForward() async {
    webViewCalls.add(#canGoForward);
    return false;
  }

  @override
  Future<bool> isLoading() async => false;

  @override
  Future<inapp.WebUri?> getUrl() async => inapp.WebUri(pages.last);

  /// One page back where there is one, as the platform's own history step.
  @override
  Future<void> goBack() async {
    webViewCalls.add(#goBack);
    if (pages.length > 1) pages.removeLast();
  }

  @override
  Future<String?> getTitle() async => webViewTitle;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (!invocation.isMethod) return null;
    webViewCalls.add(invocation.memberName);
    if (invocation.namedArguments[#userScript]
        case final inapp.UserScript script
        when invocation.memberName == #addUserScript) {
      (webViewUserScripts[opens] ??= []).add(script);
    }
    if ((
          invocation.namedArguments[#handlerName],
          invocation.namedArguments[#callback],
        )
        case (
          final String name,
          final inapp.JavaScriptHandlerFunction callback,
        ) when invocation.memberName == #addJavaScriptHandler) {
      (webViewJsHandlers[opens] ??= {})[name] = callback;
    }
    if (invocation.namedArguments[#urlRequest]
        case final inapp.URLRequest request
        when invocation.memberName == #loadUrl) {
      webViewLoads.add(request);
    }
    if (invocation.namedArguments[#settings]
        case final inapp.InAppWebViewSettings settings
        when invocation.memberName == #setSettings) {
      webViewSettingsWrites.add((
        settings: settings,
        onRule: ProcessRoute.instance.occupants.keys.toSet(),
      ));
    }
    // A completed Future<Null> passes for every Future<T?> the page awaits.
    // ignore: prefer_void_to_null
    return Future<Null>.value();
  }
}

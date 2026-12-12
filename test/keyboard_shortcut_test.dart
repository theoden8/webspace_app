import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/controllers/back_gesture_controller.dart';
import 'package:webspace/controllers/keyboard_shortcut_controller.dart';
import 'package:webspace/controllers/site_reset_controller.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/tabs_controller.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/screens/inappbrowser.dart' show InAppWebViewScreen;
import 'package:webspace/services/desktop_window.dart';
import 'package:webspace/services/keyboard_input.dart';
import 'package:webspace/services/keyboard_shortcuts.dart';
import 'package:webspace/services/shortcut_menu.dart';
import 'package:webspace/services/webview_back.dart' show kBackSettle;
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/find_toolbar.dart';
import 'package:webspace/widgets/shortcut_label.dart';
import 'package:webspace/widgets/site_menu.dart';
import 'package:webspace/widgets/url_bar.dart';

import 'helpers/isolations.dart';
import 'helpers/model_fixture.dart';
import 'helpers/real_app.dart';

/// The page as the shortcuts see it: a site picked is recorded, not shown.
class _Page implements KeyboardShortcutHost {
  _Page({required this.kioskLocked});

  @override
  final bool kioskLocked;

  final opened = <WebViewModel>[];

  @override
  bool get mounted => true;

  @override
  bool get onTop => true;

  @override
  bool focusUrlBar() => true;

  @override
  bool leavePage() => true;

  @override
  bool findInPage() => true;

  @override
  Future<void> openSite(WebViewModel site) async => opened.add(site);

  var toggled = 0;

  /// Whether the sidebar is the chosen navigation, so the key has one.
  bool sidebar = true;

  @override
  bool toggleSidebar() {
    if (!sidebar) return false;
    toggled++;
    return true;
  }
}

/// A controller the shortcut under test must not reach.
class _Untouched extends Fake
    implements TabsController, SiteResetController, BackGestureController {}

/// NAV-014: the desktop keyboard shortcuts. The keys are checked for both
/// platforms through [KeyboardShortcut.of]; the page's answers through the
/// shipped app, which `flutter test` runs as a Linux desktop, with the keys
/// sent as the embedder sends them.
void main() {
  /// What [key] asks for with [holding] down.
  Future<KeyboardShortcut?> press(
    LogicalKeyboardKey key, {
    required KeyConvention on,
    List<LogicalKeyboardKey> holding = const [],
    bool editingText = false,
  }) async {
    for (final modifier in holding) {
      await simulateKeyDownEvent(modifier);
    }
    final shortcut = KeyboardShortcut.of(
      KeyDownEvent(
        // The keys are matched by their logical key.
        physicalKey: PhysicalKeyboardKey.keyA,
        logicalKey: key,
        timeStamp: Duration.zero,
      ),
      keyboard: HardwareKeyboard.instance,
      on: on,
      editingText: editingText,
    );
    for (final modifier in holding.reversed) {
      await simulateKeyUpEvent(modifier);
    }
    return shortcut;
  }

  const control = LogicalKeyboardKey.controlLeft;
  const command = LogicalKeyboardKey.metaLeft;
  const shift = LogicalKeyboardKey.shiftLeft;
  const alt = LogicalKeyboardKey.altLeft;

  // The shipped app answers the keys of the host the test runs on: Command
  // on a Mac, Control elsewhere.
  final primary = hostIsMacOS ? command : control;

  /// [key] pressed in the app with [holding] down, the host's command key
  /// unless named.
  Future<void> chord(
    WidgetTester tester, {
    required LogicalKeyboardKey key,
    List<LogicalKeyboardKey>? holding,
  }) async {
    final held = holding ?? [primary];
    for (final modifier in held) {
      await tester.sendKeyDownEvent(modifier);
    }
    await tester.sendKeyEvent(key);
    for (final modifier in held.reversed) {
      await tester.sendKeyUpEvent(modifier);
    }
    await settleRealApp(tester);
  }

  Future<void> goBack(WidgetTester tester) => hostIsMacOS
      ? chord(tester, key: LogicalKeyboardKey.bracketLeft)
      : chord(tester, key: LogicalKeyboardKey.arrowLeft, holding: const [alt]);

  Future<void> goForward(WidgetTester tester) => hostIsMacOS
      ? chord(tester, key: LogicalKeyboardKey.bracketRight)
      : chord(tester, key: LogicalKeyboardKey.arrowRight, holding: const [alt]);

  Finder titled(String name) =>
      find.descendant(of: find.byType(AppBar), matching: find.text(name));

  group('the keys (NAV-014)', () {
    for (final convention in KeyConvention.values) {
      final mac = convention == KeyConvention.mac;
      final primary = mac ? command : control;
      final on = switch (convention) {
        KeyConvention.mac => 'on a Mac',
        KeyConvention.pc => 'on Linux and Windows',
        KeyConvention.android => 'on Android',
      };

      testWidgets('$on, the browser keys ask for the page\'s actions', (
        tester,
      ) async {
        Future<KeyboardShortcut?> chord(
          LogicalKeyboardKey key, {
          List<LogicalKeyboardKey> holding = const [],
        }) => press(key, on: convention, holding: holding);

        expect(
          await chord(LogicalKeyboardKey.keyT, holding: [primary]),
          isA<OpenNewTab>(),
        );
        expect(
          await chord(LogicalKeyboardKey.keyT,
              holding: [primary, LogicalKeyboardKey.shiftLeft]),
          isA<ReopenClosedTab>(),
          reason: 'TAB-022: the newest closed tab back, as browsers have it',
        );
        expect(
          await chord(LogicalKeyboardKey.keyW, holding: [primary]),
          isA<CloseActiveTab>(),
        );
        expect(
          await chord(LogicalKeyboardKey.keyL, holding: [primary]),
          isA<FocusUrlBar>(),
        );
        expect(
          await chord(LogicalKeyboardKey.keyR, holding: [primary]),
          isA<ReloadPage>(),
        );
        expect(await chord(LogicalKeyboardKey.f5), isA<ReloadPage>());
        expect(
          await chord(LogicalKeyboardKey.f6),
          isA<LeavePage>(),
          reason: 'Chrome\'s and Firefox\'s key between address bar and page',
        );
        expect(
          await chord(LogicalKeyboardKey.keyF, holding: [primary]),
          isA<FindInPage>(),
        );
        expect(
          await chord(LogicalKeyboardKey.tab, holding: [control]),
          isA<NextSite>(),
          reason: 'Control-Tab on every platform, a Mac\'s browsers too',
        );
        expect(
          await chord(LogicalKeyboardKey.tab, holding: [control, shift]),
          isA<PreviousSite>(),
        );
        expect(
          await chord(LogicalKeyboardKey.digit3, holding: [primary]),
          isA<SiteAt>().having((s) => s.place, 'place', 2),
        );
        expect(
          await chord(LogicalKeyboardKey.digit9, holding: [primary]),
          isA<LastSite>(),
        );
        expect(
          await chord(LogicalKeyboardKey.keyZ, holding: [primary, alt]),
          isA<ToggleSidebar>(),
          reason: "the key Firefox's sidebar answers",
        );
      });

      testWidgets('$on, the platform\'s back key goes back', (tester) async {
        final back = mac
            ? await press(
                LogicalKeyboardKey.bracketLeft,
                on: convention,
                holding: [command],
              )
            : await press(
                LogicalKeyboardKey.arrowLeft,
                on: convention,
                holding: [alt],
              );
        expect(back, isA<GoBack>());
        expect(
          await press(LogicalKeyboardKey.arrowLeft, on: convention, holding: [alt]),
          mac ? isNull : isA<GoBack>(),
          reason: 'Option-Left moves the caret a word on a Mac',
        );
        expect(
          await press(
            LogicalKeyboardKey.arrowLeft,
            on: convention,
            holding: [primary],
          ),
          mac ? isA<GoBack>() : isNull,
          reason: 'Command-Left goes back in a Mac\'s browsers; Control-Left '
              'moves the caret a word elsewhere',
        );
      });

      testWidgets('$on, the platform\'s forward key goes forward', (
        tester,
      ) async {
        final forward = mac
            ? await press(
                LogicalKeyboardKey.bracketRight,
                on: convention,
                holding: [command],
              )
            : await press(
                LogicalKeyboardKey.arrowRight,
                on: convention,
                holding: [alt],
              );
        expect(forward, isA<GoForward>());
        expect(
          await press(LogicalKeyboardKey.arrowRight, on: convention, holding: [alt]),
          mac ? isNull : isA<GoForward>(),
        );
        expect(
          await press(
            LogicalKeyboardKey.arrowRight,
            on: convention,
            holding: [primary],
          ),
          mac ? isA<GoForward>() : isNull,
        );
      });

      testWidgets('$on, a text field keeps the keys that move its caret', (
        tester,
      ) async {
        Future<KeyboardShortcut?> editing(
          LogicalKeyboardKey key, {
          required List<LogicalKeyboardKey> holding,
        }) => press(key, on: convention, holding: holding, editingText: true);

        expect(
          await editing(LogicalKeyboardKey.arrowLeft, holding: [primary]),
          isNull,
          reason: 'Command-Left takes the caret to the line\'s start',
        );
        expect(
          await editing(LogicalKeyboardKey.arrowRight, holding: [primary]),
          isNull,
        );
        expect(
          await editing(
            mac ? LogicalKeyboardKey.bracketLeft : LogicalKeyboardKey.arrowLeft,
            holding: [mac ? command : alt],
          ),
          isA<GoBack>(),
          reason: 'the platform\'s first back key goes back from the URL bar '
              'too, as its browsers\' do',
        );
        expect(
          await editing(LogicalKeyboardKey.keyR, holding: [primary]),
          isA<ReloadPage>(),
        );
      });

      testWidgets('$on, select all and the other modifier are left alone', (
        tester,
      ) async {
        expect(
          await press(LogicalKeyboardKey.keyA, on: convention, holding: [primary]),
          isNull,
          reason: 'the focused page or field selects all of its own',
        );
        expect(
          await press(
            LogicalKeyboardKey.keyT,
            on: convention,
            holding: [mac ? control : command],
          ),
          isNull,
        );
        expect(
          await press(
            LogicalKeyboardKey.keyT,
            on: convention,
            holding: [primary, alt],
          ),
          isNull,
          reason: 'an extra modifier is not New tab; with Shift it reopens '
              'a closed tab (TAB-022)',
        );
        expect(await press(LogicalKeyboardKey.keyT, on: convention), isNull);
      });

      test('$on, no two shortcuts share a key', () {
        final keys = [
          for (final (key, _) in KeyboardShortcut.keys(on: convention))
            (key.trigger, key.control, key.shift, key.alt, key.meta),
        ];
        expect(keys.toSet(), hasLength(keys.length));
      });
    }

    testWidgets('the app\'s own text field has the keys, the page does not', (
      tester,
    ) async {
      final field = FocusNode();
      final page = FocusNode();
      addTearDown(field.dispose);
      addTearDown(page.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: Column(
              children: [
                TextField(focusNode: field),
                Focus(focusNode: page, child: const SizedBox(height: 10)),
              ],
            ),
          ),
        ),
      );
      expect(KeyboardShortcuts.editingText, isFalse);
      field.requestFocus();
      await tester.pump();
      expect(KeyboardShortcuts.editingText, isTrue);
      page.requestFocus();
      await tester.pump();
      expect(KeyboardShortcuts.editingText, isFalse);
    });

    test('a held key asks once', () {
      final repeat = KeyRepeatEvent(
        physicalKey: PhysicalKeyboardKey.f5,
        logicalKey: LogicalKeyboardKey.f5,
        timeStamp: Duration.zero,
      );
      expect(
        KeyboardShortcut.of(
          repeat,
          keyboard: HardwareKeyboard.instance,
          on: KeyConvention.pc,
          editingText: false,
        ),
        isNull,
      );
    });

    test('on Linux and Windows, Ctrl-Q leaves the app; on a Mac, Command-Q is '
        'the menu\'s (NOTIF-018), and an Android app does not quit itself '
        '(NAV-019)', () async {
      expect(
          await press(LogicalKeyboardKey.keyQ,
              on: KeyConvention.pc, holding: [control]),
          isA<QuitApp>());
      expect(
          await press(LogicalKeyboardKey.keyQ,
              on: KeyConvention.mac, holding: [command]),
          isNull,
          reason: 'AppKit runs the menu\'s Quit before any view sees the key');
      expect(
          await press(LogicalKeyboardKey.keyQ,
              on: KeyConvention.android, holding: [control]),
          isNull,
          reason: 'the key goes on to the page');
    });

    test('a locked kiosk keeps reload, back and forward only (KIOSK-002)', () {
      final kept = {
        for (final (_, shortcut) in KeyboardShortcut.keys(on: KeyConvention.pc))
          if (shortcut.keptInKiosk) shortcut.runtimeType,
      };
      expect(kept, {ReloadPage, GoBack, GoForward});
    });
  });

  group('the gate (NAV-014)', () {
    final one = WebViewModel(initUrl: 'https://one.test', name: 'One');
    final two = WebViewModel(initUrl: 'https://two.test', name: 'Two');

    var quits = 0;
    final window = DesktopWindow(offered: true, exit: () async => quits++);

    KeyboardShortcutController over(
      _Page page, {
      bool siteShown = true,
      ShortcutMenu? menu,
    }) {
      final sites = SiteRuntime()
        ..isolation = fakeSharedJar()
        ..applied(SitesLoaded([one, two]))
        ..selectedWebspaceId = WebspaceId.all;
      if (siteShown) sites.seed(loaded: [one], shown: one);
      final untouched = _Untouched();
      return KeyboardShortcutController(
        sites,
        host: page,
        tabs: untouched,
        resets: untouched,
        back: untouched,
        window: window,
        menu: menu,
      );
    }

    test('a locked kiosk does not leave its site (KIOSK-002)', () {
      final page = _Page(kioskLocked: true);
      final keys = over(page);
      expect(keys.answerShortcut(const NextSite()), isFalse);
      expect(keys.answerShortcut(const SiteAt(1)), isFalse);
      expect(keys.answerShortcut(const FocusUrlBar()), isFalse);
      expect(page.opened, isEmpty);
    });

    test('Ctrl-Q leaves the app, with a site on screen or none (NOTIF-018)',
        () async {
      quits = 0;
      final page = _Page(kioskLocked: false);
      expect(over(page).answerShortcut(const QuitApp()), isTrue);
      expect(over(page, siteShown: false).answerShortcut(const QuitApp()), isTrue,
          reason: 'the webspace list is where a hidden window comes back to');
      await pumpEventQueue();
      expect(quits, 2);
    });

    test('the sidebar key cycles the sidebar where it is the navigation',
        () {
      final page = _Page(kioskLocked: false);
      expect(over(page).answerShortcut(const ToggleSidebar()), isTrue);
      expect(page.toggled, 1);
      page.sidebar = false;
      expect(over(page).answerShortcut(const ToggleSidebar()), isFalse);
      expect(over(_Page(kioskLocked: true)).answerShortcut(const ToggleSidebar()),
          isFalse);
    });

    test('a locked kiosk keeps the app (KIOSK-002)', () async {
      quits = 0;
      expect(over(_Page(kioskLocked: true)).answerShortcut(const QuitApp()),
          isFalse);
      await pumpEventQueue();
      expect(quits, 0);
    });

    test('the Mac menu bar lists what the keys run, a locked kiosk what it '
        'keeps (KIOSK-002)', () async {
      const channel =
          MethodChannel('org.codeberg.theoden8.webspace/shortcut_menu');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final listed = <List<Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        listed.add([
          for (final item in (call.arguments as Map)['items'] as List)
            (item as Map)['title'],
        ]);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final en = await AppLocalizations.delegate.load(const Locale('en'));

      over(_Page(kioskLocked: true), menu: ShortcutMenu(offered: true))
          .listInMenuBar(en);
      over(_Page(kioskLocked: false), menu: ShortcutMenu(offered: true))
          .listInMenuBar(en);
      over(_Page(kioskLocked: false), menu: ShortcutMenu(offered: false))
          .listInMenuBar(en);

      expect(listed, hasLength(2));
      expect(listed.first, ['Reload Page', 'Back', 'Forward']);
      expect(listed.last, containsAll(['New Tab', 'Next Site', 'Site 8']));
    });

    test('unlocked, the same keys move along the sites', () {
      final page = _Page(kioskLocked: false);
      final keys = over(page);
      expect(keys.answerShortcut(const NextSite()), isTrue);
      expect(keys.answerShortcut(const SiteAt(1)), isTrue);
      expect(
        keys.answerShortcut(const SiteAt(0)),
        isTrue,
        reason: 'the site on screen: taken, nothing to open',
      );
      expect(
        keys.answerShortcut(const SiteAt(5)),
        isFalse,
        reason: 'no site there, so the key goes on to the page',
      );
      expect(page.opened, [two, two]);
    });
  });

  group('the page answers them (NAV-014)', () {
    Future<void> openOne(
      WidgetTester tester, {
      Map<String, Object> prefs = const {},
    }) async {
      await pumpRealApp(
        tester,
        prefs: prefs,
        sites: [
          WebViewModel(initUrl: 'https://one.test', name: 'One'),
          WebViewModel(initUrl: 'https://two.test', name: 'Two'),
          WebViewModel(initUrl: 'https://three.test', name: 'Three'),
        ],
      );
      await openWebspace(tester, name: 'All');
      await openSiteFromDrawer(tester, name: 'One');
      await attachWebViews(tester);
    }

    testWidgets('Ctrl/Cmd-T opens a tab and Ctrl/Cmd-W closes it', (
      tester,
    ) async {
      await openOne(tester);
      final one = appSite('One');
      final first = one.activeTabId;

      await chord(tester, key: LogicalKeyboardKey.keyT);
      expect(one.tabs, hasLength(2));
      expect(one.activeTabId, isNot(first));

      await chord(tester, key: LogicalKeyboardKey.keyW);
      expect(one.tabs, hasLength(1));
      expect(one.activeTabId, first);
    });

    testWidgets('Ctrl/Cmd-L puts the cursor in the URL bar, address selected', (
      tester,
    ) async {
      await openOne(tester, prefs: {'showUrlBar': true});

      await chord(tester, key: LogicalKeyboardKey.keyL);
      final field = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(UrlBar),
          matching: find.byType(EditableText),
        ),
      );
      expect(field.focusNode.hasFocus, isTrue);
      expect(
        field.controller.selection,
        TextSelection(
          baseOffset: 0,
          extentOffset: field.controller.text.length,
        ),
      );
      expect(field.controller.text, appSite('One').currentUrl);
    });

    testWidgets('Ctrl/Cmd-R and F5 reload the page', (tester) async {
      await openOne(tester);

      webViewCalls.clear();
      await chord(tester, key: LogicalKeyboardKey.keyR);
      expect(webViewCalls, contains(#reload));

      webViewCalls.clear();
      await chord(tester, key: LogicalKeyboardKey.f5, holding: const []);
      expect(webViewCalls, contains(#reload));
    });

    testWidgets('Ctrl/Cmd-F opens and closes the find bar', (tester) async {
      await openOne(tester);

      await chord(tester, key: LogicalKeyboardKey.keyF);
      expect(find.byType(FindToolbar), findsOneWidget);
      await chord(tester, key: LogicalKeyboardKey.keyF);
      expect(find.byType(FindToolbar), findsNothing);
    });

    testWidgets('Escape in the find bar closes it', (tester) async {
      await openOne(tester);

      await chord(tester, key: LogicalKeyboardKey.keyF);
      final field = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(FindToolbar),
          matching: find.byType(EditableText),
        ),
      );
      expect(field.focusNode.hasFocus, isTrue, reason: 'the bar opens focused');
      webViewCalls.clear();
      await chord(tester, key: LogicalKeyboardKey.escape, holding: const []);
      expect(find.byType(FindToolbar), findsNothing);
      // Off Android the matches are the page script's to clear.
      expect(webViewCalls,
          contains(hostIsAndroid ? #clearMatches : #evaluateJavascript));
    });

    testWidgets('the back key goes back', (tester) async {
      await openOne(tester);

      webViewCalls.clear();
      await goBack(tester);
      await tester.pump(kBackSettle);
      expect(webViewCalls,
          contains(hostIsAndroid ? #canGoBack : #goBack),
          reason: 'the gesture\'s step through the page (NAV-002)');
    });

    testWidgets('the forward key goes forward', (tester) async {
      await openOne(tester);

      webViewCalls.clear();
      await goForward(tester);
      expect(webViewCalls, contains(#canGoForward));
    });

    testWidgets('the digits and Ctrl-Tab move along the sites', (tester) async {
      await openOne(tester);

      await chord(tester, key: LogicalKeyboardKey.digit2);
      expect(titled('Two'), findsOneWidget);
      await chord(tester, key: LogicalKeyboardKey.digit9);
      expect(titled('Three'), findsOneWidget);
      await chord(
        tester,
        key: LogicalKeyboardKey.tab,
        holding: const [control],
      );
      expect(
        titled('One'),
        findsOneWidget,
        reason: 'round from the last to the first',
      );
      await chord(
        tester,
        key: LogicalKeyboardKey.tab,
        holding: const [control, shift],
      );
      expect(titled('Three'), findsOneWidget);
      if (!hostIsMacOS) {
        await chord(tester, key: LogicalKeyboardKey.pageUp);
        expect(titled('Two'), findsOneWidget);
      }
    });

    testWidgets('a menu over the page keeps the keys', (tester) async {
      await openOne(tester);
      await tester.tap(find.byType(PopupMenuButton<SiteMenuAction>));
      await settleRealApp(tester);

      await chord(tester, key: LogicalKeyboardKey.keyT);
      expect(appSite('One').tabs, hasLength(1));
    });
  });

  group('a nested screen answers its own (NAV-014)', () {
    /// A site without tabs opens an address of another site in a nested
    /// screen over the page.
    Future<void> openNested(WidgetTester tester) async {
      final site = WebViewModel(initUrl: 'https://one.test', name: 'One')
        ..tabsEnabled = false
        ..externalLinkMode = ExternalLinkMode.inApp;
      await pumpRealApp(
        tester,
        sites: [
          site,
          WebViewModel(initUrl: 'https://two.test', name: 'Two'),
        ],
        prefs: {'showUrlBar': true},
      );
      await openWebspace(tester, name: 'All');
      await openSiteFromDrawer(tester, name: 'One');
      await attachWebViews(tester);
      await tester.enterText(
        find.byType(TextField).first,
        'https://other.test/',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await settleRealApp(tester);
      expect(find.byType(InAppWebViewScreen), findsOneWidget);
      await attachWebViews(tester);
    }

    Finder inNested(Finder finder) =>
        find.descendant(of: find.byType(InAppWebViewScreen), matching: finder);

    testWidgets('Ctrl/Cmd-R reloads the nested page, not the site behind it', (
      tester,
    ) async {
      await openNested(tester);

      webViewCalls.clear();
      await chord(tester, key: LogicalKeyboardKey.keyR);
      expect(webViewCalls.where((c) => c == #reload), hasLength(1));
    });

    testWidgets('Ctrl/Cmd-F and Ctrl/Cmd-L are the nested screen\'s', (
      tester,
    ) async {
      await openNested(tester);

      await chord(tester, key: LogicalKeyboardKey.keyF);
      expect(inNested(find.byType(FindToolbar)), findsOneWidget);
      await chord(tester, key: LogicalKeyboardKey.keyF);

      await chord(tester, key: LogicalKeyboardKey.keyL);
      final field = tester.widget<EditableText>(
        inNested(
          find.descendant(
            of: find.byType(UrlBar),
            matching: find.byType(EditableText),
          ),
        ),
      );
      expect(field.focusNode.hasFocus, isTrue);
      expect(field.controller.text, 'https://other.test/');
    });

    testWidgets('F6 takes the keys to the nested screen\'s URL bar', (
      tester,
    ) async {
      await openNested(tester);

      await chord(tester, key: LogicalKeyboardKey.f6, holding: const []);
      final field = tester.widget<EditableText>(
        inNested(
          find.descendant(
            of: find.byType(UrlBar),
            matching: find.byType(EditableText),
          ),
        ),
      );
      expect(field.focusNode.hasFocus, isTrue);
    });

    testWidgets(
      'the back key at the start of its history closes it, as back does',
      (tester) async {
        await openNested(tester);

        webViewCalls.clear();
        await goBack(tester);
        expect(webViewCalls, contains(#goBack));
        expect(find.byType(InAppWebViewScreen), findsNothing);
      },
    );

    testWidgets(
      'its menu leads with the site menu\'s row, less Home (NAV-015)',
      (tester) async {
        await openNested(tester);
        await tester.tap(inNested(find.byIcon(Icons.more_vert)));
        await settleRealApp(tester);

        final row = find
            .ancestor(
              of: find.byTooltip(RegExp('^Go Back')),
              matching: find.byType(Row),
            )
            .first;
        for (final tooltip in ['Share', 'Refresh']) {
          expect(
            find.descendant(
              of: row,
              matching: find.byTooltip(RegExp('^$tooltip')),
            ),
            findsOneWidget,
            reason: '$tooltip sits in the row beside Back',
          );
        }
        expect(find.byTooltip('Go to Home'), findsNothing);
        expect(find.text('Open in Browser'), findsOneWidget);
        webViewCalls.clear();
        await tester.tap(
          find.descendant(of: row, matching: find.byTooltip(RegExp('^Refresh'))),
        );
        await settleRealApp(tester);
        expect(webViewCalls.where((c) => c == #reload), hasLength(1));
      },
    );

    testWidgets('the forward key asks the nested page, and keeps the screen', (
      tester,
    ) async {
      await openNested(tester);

      webViewCalls.clear();
      await goForward(tester);
      expect(webViewCalls.where((c) => c == #canGoForward), hasLength(1));
      expect(find.byType(InAppWebViewScreen), findsOneWidget);
    });

    testWidgets('Ctrl/Cmd-W closes it; the page\'s keys stay the page\'s', (
      tester,
    ) async {
      await openNested(tester);

      await chord(tester, key: LogicalKeyboardKey.digit2);
      expect(
        find.byType(InAppWebViewScreen),
        findsOneWidget,
        reason: 'site switching is not the nested screen\'s',
      );

      await chord(tester, key: LogicalKeyboardKey.keyW);
      expect(find.byType(InAppWebViewScreen), findsNothing);
      expect(titled('One'), findsOneWidget);
      expect(titled('Two'), findsNothing);
    });
  });

  group('the menus name the keys (NAV-014)', () {
    const names = DefaultMaterialLocalizations();
    String label<T extends KeyboardShortcut>({required KeyConvention on}) =>
        describeKey(
          KeyboardShortcut.keyFor<T>(on: on)!,
          names: names,
          on: on,
        );
    const pc = KeyConvention.pc;
    const mac = KeyConvention.mac;

    test('as the platform\'s menus write them', () {
      expect(label<OpenNewTab>(on: pc), 'Ctrl+T');
      expect(label<OpenNewTab>(on: mac), '⌘T');
      expect(label<OpenNewTab>(on: KeyConvention.android), 'Ctrl+T');
      expect(label<GoBack>(on: pc), 'Alt+←');
      expect(label<GoBack>(on: mac), '⌘[');
      expect(label<PreviousSite>(on: pc), 'Ctrl+Shift+Tab');
      expect(label<PreviousSite>(on: mac), '⌃⇧⇥');
      expect(
        label<ReloadPage>(on: pc),
        'Ctrl+R',
        reason: 'the first of its keys, before F5',
      );
    });

    test('Android writes them only while a keyboard is attached (NAV-019)',
        () {
      addTearDown(() => KeyboardInput.attached.value = false);
      KeyboardInput.attached.value = false;
      expect(KeyConvention.android.writesKeys, isFalse);
      expect(KeyConvention.pc.writesKeys, isTrue);
      expect(KeyConvention.mac.writesKeys, isTrue);
      KeyboardInput.attached.value = true;
      expect(KeyConvention.android.writesKeys, isTrue);
    });

    testWidgets('the site menu shows New tab and Find in page with theirs', (
      tester,
    ) async {
      await pumpRealApp(
        tester,
        sites: [WebViewModel(initUrl: 'https://one.test', name: 'One')],
      );
      await openWebspace(tester, name: 'All');
      await openSiteFromDrawer(tester, name: 'One');
      await tester.tap(find.byType(PopupMenuButton<SiteMenuAction>));
      await settleRealApp(tester);

      Finder keysOf(String item) => find.descendant(
        of: find.ancestor(of: find.text(item), matching: find.byType(Row)),
        matching: find.byType(ShortcutKeys),
      );
      expect(
        tester.widget<ShortcutKeys>(keysOf('New tab')).keys,
        hostIsMacOS ? '⌘T' : 'Ctrl+T',
      );
      expect(
        tester.widget<ShortcutKeys>(keysOf('Find')).keys,
        hostIsMacOS ? '⌘F' : 'Ctrl+F',
      );
      expect(keysOf('Settings'), findsNothing);
    });

    testWidgets('the menu\'s Back and Refresh buttons name theirs', (
      tester,
    ) async {
      await pumpRealApp(
        tester,
        sites: [WebViewModel(initUrl: 'https://one.test', name: 'One')],
      );
      await openWebspace(tester, name: 'All');
      await openSiteFromDrawer(tester, name: 'One');
      await tester.tap(find.byType(PopupMenuButton<SiteMenuAction>));
      await settleRealApp(tester);

      expect(
        find.byTooltip(hostIsMacOS ? 'Go Back\n⌘[' : 'Go Back\nAlt+←'),
        findsOneWidget,
      );
      expect(
        find.byTooltip(hostIsMacOS ? 'Refresh\n⌘R' : 'Refresh\nCtrl+R'),
        findsOneWidget,
      );
      expect(find.byTooltip('Share'), findsOneWidget, reason: 'no key runs it');
    });
  });
}

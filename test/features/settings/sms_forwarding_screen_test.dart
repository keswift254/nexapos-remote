import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/data/payments/sms_forwarding.dart';
import 'package:nexapos_mobile/features/settings/sms_forwarding_screen.dart';

/// "M-Pesa messages from this phone" (Android): the owner asked, 2026-11-25, for Android phones to pass the till's
/// payment messages on too, like the iPhone Shortcut. The screen checks the key with the shop, asks Android for the
/// SMS permission, and only then switches passing on on.

const _key = 'npk_e58e0eec8584c2e192fb25f8515a2634430be62c0295a5c8';
const _address = 'https://sync.test/index.php?action=payment_inbox_ingest';

/// The native side, in memory.
class _FakeForwarding implements SmsForwarding {
  bool enabled = false;
  bool permission = false;
  bool grantOnAsk = true;
  String? key;
  String? address;
  String? lastResult;
  int waiting = 0;
  final calls = <String>[];

  // Over the shop's Wi-Fi, to the PC.
  bool wifiEnabled = false;
  String? wifiAddress;
  String? wifiLastResult;
  int wifiWaiting = 0;
  ({int? status, String reason, String? address}) wifiTest = (status: 200, reason: '', address: '192.168.1.10:47825');

  @override
  Future<SmsForwardingStatus> status() async {
    calls.add('status');
    return SmsForwardingStatus(
      enabled: enabled,
      permission: permission,
      keyEnd: key?.substring(key!.length - 4),
      lastAt: lastResult == null ? null : DateTime(2026, 11, 25, 14, 15),
      lastSender: lastResult == null ? null : 'MPESA',
      lastResult: lastResult,
      passedOn: lastResult == 'recorded' ? 1 : 0,
      waiting: waiting,
      sdk: 34,
      wifiEnabled: wifiEnabled,
      wifiAddress: wifiAddress,
      wifiLastResult: wifiLastResult,
      wifiLastAt: wifiLastResult == null ? null : DateTime(2026, 12, 6, 10, 15),
      wifiPassedOn: wifiLastResult == 'recorded' ? 1 : 0,
      wifiWaiting: wifiWaiting,
    );
  }

  @override
  Future<bool> enableWifi(String link) async {
    calls.add('enableWifi');
    final setup = wifiTillSetupFrom(link);
    if (setup == null) return false;
    wifiEnabled = true;
    wifiAddress = setup.address;
    return true;
  }

  @override
  Future<void> disableWifi() async {
    calls.add('disableWifi');
    wifiEnabled = false;
  }

  @override
  Future<({int? status, String reason, String? address})> testWifi() async {
    calls.add('testWifi');
    return wifiTest;
  }

  @override
  Future<bool> enable({required String key, required String address}) async {
    calls.add('enable');
    this.key = key;
    this.address = address;
    enabled = true;
    return true;
  }

  @override
  Future<void> disable() async {
    calls.add('disable');
    enabled = false;
  }

  @override
  Future<bool> requestPermission() async {
    calls.add('requestPermission');
    if (grantOnAsk) permission = true;
    return permission;
  }

  @override
  Future<bool> openAppSettings() async {
    calls.add('openAppSettings');
    return true;
  }
}

void main() {
  late _FakeForwarding forwarding;
  late List<http.Request> checks;

  Future<void> pump(
    WidgetTester tester, {
    int keyStatus = 200,
    bool offline = false,
    String? initialKey,
    bool supported = true,
  }) async {
    checks = [];
    final client = MockClient((request) async {
      checks.add(request);
      if (offline) throw http.ClientException('offline');
      return http.Response('{"success":true,"reason":"not_a_payment"}', keyStatus);
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [smsForwardingProvider.overrideWithValue(forwarding)],
      child: MaterialApp(
        home: SmsForwardingScreen(address: _address, httpClient: client, initialKey: initialKey, supported: supported),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tapTurnOn(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const Key('sms-turn-on')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sms-turn-on')));
    await tester.pumpAndSettle();
  }

  setUp(() => forwarding = _FakeForwarding());

  testWidgets('pasting the set-up link and turning on: key checked, permission asked, then switched on', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('sms-status-off')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('sms-key-field')), 'https://nexapos.cc/lite/phone.html#k=$_key');
    await tapTurnOn(tester);

    expect(checks, hasLength(1), reason: 'the key is checked with the shop first');
    expect(checks.single.url.toString(), _address);
    expect(forwarding.calls.where((c) => c != 'status'), ['requestPermission', 'enable'], reason: 'permission before switching on');
    expect(forwarding.key, _key, reason: 'the key, not the whole link');
    expect(forwarding.address, _address);
    expect(find.byKey(const Key('sms-status-on')), findsOneWidget);
    expect(find.text('On: payment messages are passed on'), findsOneWidget);
    expect(find.byKey(const Key('sms-problem')), findsNothing);
  });

  testWidgets('a key the shop does not know: nothing is asked or switched on, and the person is told', (tester) async {
    await pump(tester, keyStatus: 401);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    expect(forwarding.calls, isNot(contains('requestPermission')));
    expect(forwarding.calls, isNot(contains('enable')));
    expect(find.textContaining('The shop does not know this key'), findsOneWidget);
  });

  // Owner, 2026-12-30 (Android 15): "App was denied access to SMS" - Android refuses at once for an app installed from
  // a file. The steps come up right away, with a button to App info, and coming back with SMS allowed finishes it.
  Future<void> backToTheApp(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('Android says no: nothing is switched on, and the restricted-settings steps come up at once', (tester) async {
    forwarding.grantOnAsk = false;
    await pump(tester);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    expect(forwarding.calls, isNot(contains('enable')));
    expect(find.byKey(const Key('sms-denied-dialog')), findsOneWidget);
    expect(find.textContaining('App was denied access to SMS'), findsWidgets);
    expect(find.textContaining('Allow restricted settings'), findsWidgets);
    await tester.tap(find.byKey(const Key('sms-denied-open-settings')));
    await tester.pumpAndSettle();
    expect(forwarding.calls, contains('openAppSettings'));
    expect(find.byKey(const Key('sms-denied-dialog')), findsNothing);
    expect(find.byKey(const Key('sms-permission-help')), findsOneWidget, reason: 'the steps stay on the page');
  });

  testWidgets('back from App info with SMS allowed: it switches on by itself', (tester) async {
    forwarding.grantOnAsk = false;
    await pump(tester);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    await tester.tap(find.byKey(const Key('sms-denied-open-settings')));
    await tester.pumpAndSettle();
    // In App info: Allow restricted settings, then Permissions > SMS > Allow.
    forwarding.permission = true;
    await backToTheApp(tester);
    expect(forwarding.calls.where((c) => c == 'enable').length, 1);
    expect(find.text('On: payment messages are passed on'), findsOneWidget);
    expect(find.byKey(const Key('sms-permission-help')), findsNothing);
  });

  testWidgets('back from App info still not allowed: nothing is switched on, the steps stay', (tester) async {
    forwarding.grantOnAsk = false;
    await pump(tester);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(forwarding.calls, isNot(contains('openAppSettings')));
    await backToTheApp(tester);
    expect(forwarding.calls, isNot(contains('enable')));
    expect(find.byKey(const Key('sms-permission-help')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('sms-open-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sms-open-settings')));
    await tester.pumpAndSettle();
    expect(forwarding.calls, contains('openAppSettings'));
  });

  testWidgets('no internet to check the key: it is switched on anyway, and the messages wait', (tester) async {
    await pump(tester, offline: true);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    expect(forwarding.calls, contains('enable'));
    expect(find.byKey(const Key('sms-note')), findsOneWidget);
  });

  testWidgets('something that is not a key: nothing is sent anywhere', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const Key('sms-key-field')), 'my password');
    await tapTurnOn(tester);
    expect(checks, isEmpty);
    expect(forwarding.calls.where((c) => c != 'status'), isEmpty);
    expect(find.byKey(const Key('sms-problem')), findsOneWidget);
  });

  testWidgets('a key handed over by "Use this phone" is filled in', (tester) async {
    await pump(tester, initialKey: _key);
    expect(find.text(_key), findsOneWidget);
  });

  testWidgets('on: the last message, what the shop said, what is waiting; turning off asks first', (tester) async {
    forwarding
      ..enabled = true
      ..permission = true
      ..key = _key
      ..lastResult = 'recorded'
      ..waiting = 2;
    await pump(tester);
    expect(find.text('Key ending ...a5c8'), findsOneWidget);
    expect(find.text('25 Nov, 14:15 from MPESA'), findsOneWidget);
    expect(find.text('Recorded as a payment received.'), findsOneWidget);
    expect(find.text('2 messages are waiting for internet.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sms-turn-off')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep it on'));
    await tester.pumpAndSettle();
    expect(forwarding.calls, isNot(contains('disable')));

    await tester.tap(find.byKey(const Key('sms-turn-off')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sms-turn-off-confirm')));
    await tester.pumpAndSettle();
    expect(forwarding.calls, contains('disable'));
    expect(find.byKey(const Key('sms-status-off')), findsOneWidget);
  });

  testWidgets('switched on but the permission was taken away: it says so and offers to allow it again', (tester) async {
    forwarding
      ..enabled = true
      ..permission = false
      ..key = _key;
    await pump(tester);
    expect(find.text('On, but Android does not let it receive messages'), findsOneWidget);
    expect(find.byKey(const Key('sms-permission-help')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sms-allow-again')));
    await tester.pumpAndSettle();
    expect(forwarding.calls, contains('requestPermission'));
    expect(find.text('On: payment messages are passed on'), findsOneWidget);
  });

  testWidgets('not an Android phone: it says how an iPhone does it, and touches nothing', (tester) async {
    await pump(tester, supported: false);
    expect(find.byKey(const Key('sms-not-android')), findsOneWidget);
    expect(find.byKey(const Key('sms-turn-on')), findsNothing);
    expect(forwarding.calls, isEmpty);
  });

  testWidgets('it fits a 360-pixel-wide phone', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    forwarding.grantOnAsk = false;
    await pump(tester);
    await tester.enterText(find.byKey(const Key('sms-key-field')), _key);
    await tapTurnOn(tester);
    expect(tester.takeException(), isNull);
  });

  group("over the shop's Wi-Fi, to the PC", () {
    const wifiKey = 'nwk_000102030405060708090a0b0c0d0e0f1011121314151617';
    const link = 'https://nexapos.cc/lite/phone.html#w=$wifiKey&a=192.168.1.10:47825';

    Future<void> tapWifi(WidgetTester tester, String key) async {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets("pasting the PC's link: permission asked, switched on, and the PC asked whether it takes this phone", (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('sms-wifi-off')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('sms-wifi-link')), link);
      await tapWifi(tester, 'sms-wifi-turn-on');
      expect(forwarding.calls.where((c) => c != 'status'), ['requestPermission', 'enableWifi', 'testWifi']);
      expect(find.byKey(const Key('sms-wifi-on')), findsOneWidget);
      expect(find.text('On: sending to the PC at 192.168.1.10:47825'), findsOneWidget);
      expect(find.textContaining('The PC answered: it takes this phone'), findsOneWidget);
      expect(forwarding.enabled, isFalse, reason: 'passing on to the shop server is a separate switch');
    });

    testWidgets("Android says no to the Wi-Fi way too: back from App info with SMS allowed, it switches on", (tester) async {
      forwarding.grantOnAsk = false;
      await pump(tester);
      await tester.enterText(find.byKey(const Key('sms-wifi-link')), link);
      await tapWifi(tester, 'sms-wifi-turn-on');
      expect(find.byKey(const Key('sms-denied-dialog')), findsOneWidget);
      expect(forwarding.calls, isNot(contains('enableWifi')));
      await tester.tap(find.byKey(const Key('sms-denied-open-settings')));
      await tester.pumpAndSettle();
      forwarding.permission = true;
      await backToTheApp(tester);
      expect(forwarding.calls.where((c) => c == 'enableWifi').length, 1);
    });

    testWidgets("something that is not the PC's link: nothing is switched on", (tester) async {
      await pump(tester);
      await tester.enterText(find.byKey(const Key('sms-wifi-link')), _key);
      await tapWifi(tester, 'sms-wifi-turn-on');
      expect(forwarding.calls, isNot(contains('enableWifi')));
      expect(forwarding.calls, isNot(contains('requestPermission')));
      expect(find.byKey(const Key('sms-wifi-problem')), findsOneWidget);
    });

    group('a key in the wrong box (the PC shows two)', () {
      Future<void> tryTop(WidgetTester tester, String text) async {
        await tester.enterText(find.byKey(const Key('sms-key-field')), text);
        await tapTurnOn(tester);
      }

      Future<void> tryWifi(WidgetTester tester, String text) async {
        await tester.enterText(find.byKey(const Key('sms-wifi-link')), text);
        await tapWifi(tester, 'sms-wifi-turn-on');
      }

      void nothingDone() {
        expect(checks, isEmpty, reason: 'nothing sent to the shop');
        expect(forwarding.calls.where((c) => c != 'status'), isEmpty, reason: 'nothing asked or switched on');
      }

      testWidgets("the PC's Wi-Fi key in the shop server box: told where it goes", (tester) async {
        await pump(tester);
        await tryTop(tester, wifiKey);
        expect(
          find.text("That is the PC's Wi-Fi key. It goes in the box below, Over the shop's Wi-Fi: paste the Link from the "
              'PC there (not the Key).'),
          findsOneWidget,
        );
        nothingDone();
      });

      testWidgets("the PC's Wi-Fi link in the shop server box: moved to the Wi-Fi box, and it works from there",
          (tester) async {
        await pump(tester);
        await tryTop(tester, link);
        expect(find.textContaining("That is the PC's Wi-Fi link. It goes in the box below"), findsOneWidget);
        nothingDone();
        final top = tester.widget<TextField>(find.byKey(const Key('sms-key-field')));
        final wifi = tester.widget<TextField>(find.byKey(const Key('sms-wifi-link')));
        expect(top.controller!.text, isEmpty);
        expect(wifi.controller!.text, link);
        await tapWifi(tester, 'sms-wifi-turn-on');
        expect(forwarding.calls.where((c) => c != 'status'), ['requestPermission', 'enableWifi', 'testWifi']);
        expect(forwarding.enabled, isFalse);
        expect(find.textContaining("That is the PC's Wi-Fi link"), findsNothing, reason: 'done: the hint goes');
      });

      testWidgets("the PC's Wi-Fi key in the shop server box while the Wi-Fi is already on: no box below to point at",
          (tester) async {
        forwarding
          ..wifiEnabled = true
          ..permission = true
          ..wifiAddress = '192.168.1.10:47825';
        await pump(tester);
        await tryTop(tester, link);
        expect(find.textContaining("sending over the shop's Wi-Fi is already on (below). This box takes the shop server "
            'key: it starts with npk_.'), findsOneWidget);
        nothingDone();
      });

      testWidgets('only the Wi-Fi key, without the address: told to copy the Link', (tester) async {
        await pump(tester);
        await tryWifi(tester, wifiKey);
        expect(
          find.text("That is only the key. On the PC, copy the Link (the first row, for the Android app): it also carries "
              "the PC's address."),
          findsOneWidget,
        );
        nothingDone();
      });

      testWidgets('the shop server key in the Wi-Fi box: told it goes in the box above', (tester) async {
        await pump(tester);
        await tryWifi(tester, _key);
        expect(find.text('That is the shop server key: it goes in the box above.'), findsOneWidget);
        nothingDone();
        await tryWifi(tester, 'https://nexapos.cc/lite/phone.html#k=$_key');
        expect(find.text('That is the shop server key: it goes in the box above.'), findsOneWidget);
      });

      testWidgets('the shop server key in the Wi-Fi box while passing on to the server is on: no box above',
          (tester) async {
        forwarding
          ..enabled = true
          ..permission = true
          ..key = _key;
        await pump(tester);
        await tryWifi(tester, _key);
        expect(find.textContaining('passing on to the shop server is already on (above). This box takes the Link from '
            'the PC.'), findsOneWidget);
        expect(forwarding.calls, isNot(contains('enableWifi')));
      });

      testWidgets('anything else in the Wi-Fi box: where to find the link, as before', (tester) async {
        await pump(tester);
        await tryWifi(tester, 'my password');
        expect(find.textContaining('Paste the link the PC shows'), findsOneWidget);
        nothingDone();
      });
    });

    testWidgets('the PC cannot be reached, or refuses the key: said plainly', (tester) async {
      forwarding
        ..wifiEnabled = true
        ..permission = true
        ..wifiAddress = '192.168.1.10:47825'
        ..wifiTest = (status: null, reason: '', address: '192.168.1.10:47825');
      await pump(tester);
      await tapWifi(tester, 'sms-wifi-test');
      expect(find.textContaining('The PC could not be reached'), findsOneWidget);
      forwarding.wifiTest = (status: 401, reason: 'bad_key', address: '192.168.1.10:47825');
      await tapWifi(tester, 'sms-wifi-test');
      expect(find.textContaining('The PC refused this phone'), findsOneWidget);
    });

    testWidgets('on: what the PC said last, what waits; turning off asks first and leaves the shop server alone', (tester) async {
      forwarding
        ..enabled = true
        ..permission = true
        ..key = _key
        ..wifiEnabled = true
        ..wifiAddress = '192.168.1.10:47825'
        ..wifiLastResult = 'waiting'
        ..wifiWaiting = 2;
      await pump(tester);
      expect(find.text(smsForwardingWifiResultWords('waiting')), findsOneWidget);
      expect(find.text('2 messages are waiting for the PC.'), findsOneWidget);
      await tapWifi(tester, 'sms-wifi-turn-off');
      await tester.tap(find.byKey(const Key('sms-wifi-off-confirm')));
      await tester.pumpAndSettle();
      expect(forwarding.calls, contains('disableWifi'));
      expect(forwarding.calls, isNot(contains('disable')));
      expect(find.byKey(const Key('sms-wifi-off')), findsOneWidget);
      expect(forwarding.enabled, isTrue, reason: 'passing on to the shop server goes on');
    });

    test("the PC's link is read as the phone's native side reads it", () {
      expect(wifiTillSetupFrom(link), (key: wifiKey, address: '192.168.1.10:47825'));
      expect(wifiTillSetupFrom('  $link  '), isNotNull);
      expect(wifiTillSetupFrom('#a=10.0.0.5:47825&w=$wifiKey'), (key: wifiKey, address: '10.0.0.5:47825'));
      expect(wifiTillSetupFrom('https://nexapos.cc/lite/phone.html#k=$_key'), isNull);
      expect(wifiTillSetupFrom('#w=$wifiKey&a=192.168.1.300:47825'), isNull);
      expect(wifiTillSetupFrom('#w=$wifiKey&a=192.168.1.10:70000'), isNull);
      expect(wifiTillSetupFrom('#w=$wifiKey&a=printer.local:47825'), isNull);
      expect(wifiTillSetupFrom('#w=${wifiKey.toUpperCase()}&a=192.168.1.10:47825'), isNull);
    });
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/lan_sync_service.dart';
import 'package:nexapos_mobile/domain/services/sensitive_action_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_listener.dart';
import 'package:nexapos_mobile/features/settings/wifi_till_card.dart';
import 'package:qr_flutter/qr_flutter.dart';

const _key = 'nwk_000102030405060708090a0b0c0d0e0f1011121314151617';

class _Session extends SessionNotifier {
  @override
  User? build() => User(id: 'admin-1', role: UserRole.admin, name: 'Owner', username: 'owner', passwordHash: 'x', status: 'active');
}

class _Passwords implements SensitiveActionService {
  final tried = <String>[];

  @override
  Future<String> verifyPassword(String username, String password, {Set<UserRole> roles = administratorsOnly}) async {
    tried.add('$username:$password');
    if (password != 'right') throw StateError('Administrator credentials were not accepted.');
    return 'admin-1';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lan implements LanSyncService {
  WifiTillPeer? peer;
  @override
  WifiTillPeer? get tillPeer => peer;
  @override
  Future<Map<String, dynamic>?> askTillInbox(Map<String, dynamic> request) async => null;
  @override
  Future<void> syncNow() async {}
  @override
  Future<void> refreshCredentials() async {}
  @override
  Future<void> dispose() async {}
}

class _Listener extends WifiTillListener {
  @override
  final WifiTillInbox inbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
  bool on = false;
  String? currentKey;
  String? failure;
  final calls = <String>[];
  List<WifiTillAddress> found = const [
    WifiTillAddress(address: '192.168.1.10', adapter: 'Wi-Fi'),
    WifiTillAddress(address: '10.0.0.7', adapter: 'Ethernet'),
  ];

  @override
  bool get supported => true;
  @override
  bool get enabled => on;
  @override
  bool get listening => on && failure == null;
  @override
  String? get error => on ? failure : null;
  @override
  String? get key => currentKey;
  @override
  List<WifiTillPhoneMessage> get recentMessages =>
      on ? [WifiTillPhoneMessage(at: DateTime(2026, 12, 6, 10, 15), answer: 'recorded', code: 'UKJ1ABC2DE')] : const [];
  @override
  Future<void> startIfEnabled() async {}
  @override
  Future<void> enable() async {
    calls.add('enable');
    currentKey ??= _key;
    on = true;
    notifyListeners();
  }

  @override
  Future<void> disable() async {
    calls.add('disable');
    on = false;
    notifyListeners();
  }

  @override
  Future<void> replaceKey() async {
    calls.add('replaceKey');
    currentKey = 'nwk_${'9' * 48}';
    notifyListeners();
  }

  @override
  Future<List<WifiTillAddress>> addresses() async => found;
  @override
  Future<bool> inboxInUse() async => on;
}

/// Settings > M-Pesa Till Phone, "Over the shop's Wi-Fi": this device receives the till phone's messages itself.
void main() {
  late _Listener listener;
  late _Passwords passwords;
  late _Lan lan;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        wifiTillListenerProvider.overrideWithValue(listener),
        sensitiveActionProvider.overrideWithValue(passwords),
        lanSyncServiceProvider.overrideWithValue(lan),
      ],
      child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: WifiTillCard()))),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> password(WidgetTester tester, String typed) async {
    await tester.enterText(find.byKey(const Key('wifi-till-password')), typed);
    await tester.tap(find.byKey(const Key('wifi-till-password-ok')));
    await tester.pumpAndSettle();
  }

  setUp(() {
    listener = _Listener();
    passwords = _Passwords();
    lan = _Lan();
  });

  testWidgets('turning on needs the administrator\'s password; then the setup code (the key) is shown', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-address')), findsNothing);
    await tester.tap(find.byKey(const Key('wifi-till-switch')));
    await tester.pumpAndSettle();
    await password(tester, 'wrong');
    expect(listener.calls, isEmpty);
    expect(find.text('Administrator credentials were not accepted.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('wifi-till-switch')));
    await tester.pumpAndSettle();
    await password(tester, 'right');
    expect(passwords.tried, ['owner:wrong', 'owner:right']);
    expect(listener.calls, ['enable']);
    expect(find.text('Receiving at http://192.168.1.10:47825/payment'), findsOneWidget);
    expect(find.byKey(const Key('wifi-till-setup-panel')), findsOneWidget);
    final qr = tester.widget<QrImageView>(find.byKey(const Key('wifi-till-qr')));
    expect(qr, isNotNull);
    expect(find.text('https://nexapos.cc/lite/phone.html#w=$_key&a=192.168.1.10:47825'), findsOneWidget);
    expect(find.text('http://192.168.1.10:47825/payment'), findsOneWidget);
    expect(find.text(_key), findsOneWidget);
    expect(find.textContaining('Payment received (UKJ1ABC2DE)'), findsOneWidget);
    // The key is for the iPhone Shortcuts: an Android phone takes the Link (the owner pasted the key, 2026-12-06).
    expect(find.text('Key (for the iPhone Shortcuts only)'), findsOneWidget);
    expect(find.text('Link (for the Android app)'), findsOneWidget);
    // What the key can do, and that messages sent with it are checked.
    expect(find.byKey(const Key('wifi-till-key-warning')), findsOneWidget);
    expect(find.textContaining('Give this key to the till phone only.'), findsOneWidget);
    expect(find.textContaining('listed under Payments to check'), findsOneWidget);
  });

  testWidgets('the setup code is hidden again, and showing it once more asks for the password', (tester) async {
    listener
      ..on = true
      ..currentKey = _key;
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-setup-panel')), findsNothing);
    expect(find.text(_key), findsNothing, reason: 'never on screen unasked');
    await tester.tap(find.byKey(const Key('wifi-till-setup')));
    await tester.pumpAndSettle();
    await password(tester, 'right');
    expect(find.byKey(const Key('wifi-till-setup-panel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi-till-setup')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-till-setup-panel')), findsNothing);
  });

  testWidgets('another network picked: the setup code follows it', (tester) async {
    listener
      ..on = true
      ..currentKey = _key;
    await pump(tester);
    await tester.tap(find.byKey(const Key('wifi-till-address-10.0.0.7')));
    await tester.pumpAndSettle();
    expect(find.text('Receiving at http://10.0.0.7:47825/payment'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi-till-setup')));
    await tester.pumpAndSettle();
    await password(tester, 'right');
    expect(find.text('https://nexapos.cc/lite/phone.html#w=$_key&a=10.0.0.7:47825'), findsOneWidget);
  });

  testWidgets('another device of the shop already receives: this one is not turned on', (tester) async {
    lan.peer = const WifiTillPeer(deviceId: 'pc-2', address: '192.168.1.20', port: 50000);
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-other')), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi-till-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-till-password')), findsNothing);
    expect(listener.calls, isEmpty);
    expect(find.textContaining('already receives the M-Pesa messages'), findsOneWidget);
  });

  testWidgets('turning off asks first', (tester) async {
    listener
      ..on = true
      ..currentKey = _key;
    await pump(tester);
    await tester.tap(find.byKey(const Key('wifi-till-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('wifi-till-off-confirm')));
    await tester.pumpAndSettle();
    expect(listener.calls, ['disable']);
    expect(find.byKey(const Key('wifi-till-address')), findsNothing);
  });

  testWidgets('a new key: asked twice (are you sure, then the password), then shown', (tester) async {
    listener
      ..on = true
      ..currentKey = _key;
    await pump(tester);
    await tester.tap(find.byKey(const Key('wifi-till-new-key')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await password(tester, 'right');
    expect(listener.calls, ['replaceKey']);
    expect(find.text('nwk_${'9' * 48}'), findsOneWidget);
  });

  testWidgets('the port taken: said plainly', (tester) async {
    listener
      ..on = true
      ..currentKey = _key
      ..failure = 'This device cannot receive on port 47825.';
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-error')), findsOneWidget);
    expect(find.byKey(const Key('wifi-till-address')), findsNothing);
  });

  testWidgets('codes waiting to be told to the shop server, and a conflict, are shown', (tester) async {
    listener
      ..on = true
      ..currentKey = _key;
    await listener.inbox.ingest('UKJ1ABC2DE Confirmed. You have received Ksh1,500.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA');
    await listener.inbox.ingest('UKJ1ABC2DF Confirmed. You have received Ksh250.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM',
        sender: 'MPESA');
    await listener.inbox.claim(
        code: 'UKJ1ABC2DE', saleId: '11111111-1111-4111-8111-111111111111', saleNumber: 'S-0001', amountCents: 150000);
    await listener.inbox.claim(
        code: 'UKJ1ABC2DF', saleId: '22222222-2222-4222-8222-222222222222', saleNumber: 'S-0002', amountCents: 25000);
    await listener.inbox
        .reported(code: 'UKJ1ABC2DF', saleId: '22222222-2222-4222-8222-222222222222', usedOnSale: 'S-0042');
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-waiting')), findsOneWidget);
    expect(find.textContaining('1 M-Pesa code was used here'), findsOneWidget);
    expect(find.byKey(const Key('wifi-till-conflict-UKJ1ABC2DF')), findsOneWidget);
    expect(find.textContaining('the shop server says sale S-0042 had already used it'), findsOneWidget);
  });

  group('payments to check', () {
    const phone = WifiTillSource(kind: 'key', agent: 'iPhone', address: '192.168.1.23');
    const laptop = WifiTillSource(kind: 'key', agent: 'curl', address: '192.168.1.40');
    late DateTime now;
    late WifiTillInbox timed;

    String sms(String code, String amount, String who) =>
        '$code Confirmed. You have received Ksh$amount from $who 0712345678 on 6/12/26 at 10:15 AM';

    WifiTillServerPayment server(String code, int cents) =>
        (code: code, messageReceived: true, amountCents: cents, at: now);

    setUp(() async {
      now = DateTime.utc(2026, 12, 6, 7);
      timed = WifiTillInbox(storage: MemoryWifiTillInboxStorage(), now: () => now);
      listener = _TimedListener(timed)
        ..on = true
        ..currentKey = _key;
    });

    testWidgets('each one with why it may be made up; the owner marks them checked, one or all', (tester) async {
      // The shop server confirms the till phone's messages: it is the witness, and the iPhone's way is learnt.
      await timed.ingest(sms('UKJ1ABC2DA', '10.00', 'A B'), sender: 'MPESA', source: phone);
      await timed.compareWithServer([server('UKJ1ABC2DA', 1000)]);
      // Never reached the server, and used on a sale.
      await timed.ingest(sms('UKJ1ABC2DC', '300.00', 'E F'), sender: 'MPESA', source: phone);
      now = now.add(const Duration(seconds: 20));
      await timed.compareWithServer([]);
      now = now.add(const Duration(minutes: 31));
      await timed.compareWithServer([]);
      await timed.claim(
          code: 'UKJ1ABC2DC', saleId: '33333333-3333-4333-8333-333333333333', saleNumber: 'S-0007', amountCents: 30000);
      // From a laptop.
      await timed.ingest(sms('UKJ1ABC2DB', '2,000.00', 'C D'), sender: 'MPESA', source: laptop);
      // A second message for another amount.
      await timed.ingest(sms('UKJ1ABC2DD', '40.00', 'G H'), sender: 'MPESA', source: phone);
      await timed.ingest(sms('UKJ1ABC2DD', '4,000.00', 'G H'), sender: 'MPESA', source: laptop);
      await timed.compareWithServer([server('UKJ1ABC2DD', 4000)]);
      // The server has it for another amount.
      await timed.ingest(sms('UKJ1ABC2DE', '5,000.00', 'I J'), sender: 'MPESA', source: phone);
      await timed.compareWithServer([server('UKJ1ABC2DE', 500)]);
      await pump(tester);

      expect(find.byKey(const Key('wifi-till-checks')), findsOneWidget);
      expect(find.text('Payments to check (4)'), findsOneWidget);
      expect(find.textContaining('It was sent by curl, sending the key, not the way the till phone sends its messages '
          '(an iPhone Shortcut).'), findsOneWidget);
      expect(find.textContaining('The till phone never passed this message on to the shop server, although the internet '
          'was working when it came.'), findsOneWidget);
      expect(find.textContaining('used on sale S-0007'), findsOneWidget);
      expect(find.textContaining('and sale S-0007 was not paid.'), findsOneWidget);
      expect(find.textContaining('A second message with this code came from curl, sending the key at 192.168.1.40, saying'),
          findsOneWidget);
      expect(find.textContaining('The shop server\'s message for this code says'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wifi-till-checked-UKJ1ABC2DB')));
      await tester.pumpAndSettle();
      expect(find.text('Checked UKJ1ABC2DB?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wifi-till-checked-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi-till-check-UKJ1ABC2DB')), findsNothing);
      expect(find.text('Payments to check (3)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wifi-till-checked-all')));
      await tester.pumpAndSettle();
      expect(find.text('Mark all 3 as checked?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Payments to check (3)'), findsOneWidget, reason: 'nothing marked');
      await tester.tap(find.byKey(const Key('wifi-till-checked-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wifi-till-checked-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi-till-checks')), findsNothing);
      expect(timed.toCheck.value, 0);
    });

    testWidgets('a shop server that never got any of the messages cannot check them: said so', (tester) async {
      await timed.ingest(sms('UKJ1ABC2DA', '10.00', 'A B'), sender: 'MPESA', source: phone);
      await timed.compareWithServer([]);
      now = now.add(const Duration(hours: 1));
      await pump(tester);
      expect(find.byKey(const Key('wifi-till-no-witness')), findsOneWidget);
      expect(find.byKey(const Key('wifi-till-checks')), findsNothing);
    });

    testWidgets('the server missed the last three messages: the till phone may no longer pass them on', (tester) async {
      await timed.ingest(sms('UKJ1ABC2DA', '10.00', 'A B'), sender: 'MPESA', source: phone);
      await timed.compareWithServer([server('UKJ1ABC2DA', 1000)]);
      now = now.add(const Duration(minutes: 1));
      for (final code in ['UKJ1ABC2DB', 'UKJ1ABC2DC', 'UKJ1ABC2DD']) {
        await timed.ingest(sms(code, '10.00', 'A B'), sender: 'MPESA', source: phone);
      }
      await timed.compareWithServer([]);
      now = now.add(const Duration(minutes: 31));
      await timed.compareWithServer([]);
      await pump(tester);
      expect(find.byKey(const Key('wifi-till-witness-gone')), findsOneWidget);
      expect(find.textContaining('last 3 messages'), findsOneWidget);
      expect(find.text('Payments to check (3)'), findsOneWidget);
    });
  });

  testWidgets('where a device cannot listen (the web), nothing is shown', (tester) async {
    listener = _NoListener();
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-card')), findsNothing);
  });
}

class _NoListener extends _Listener {
  @override
  bool get supported => false;
}

class _TimedListener extends _Listener {
  _TimedListener(this.timed);
  final WifiTillInbox timed;

  @override
  WifiTillInbox get inbox => timed;
}

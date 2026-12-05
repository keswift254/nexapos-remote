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

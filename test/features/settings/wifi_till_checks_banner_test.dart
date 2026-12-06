import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_listener.dart';
import 'package:nexapos_mobile/features/settings/wifi_till_checks_banner.dart';

var _role = UserRole.admin;

class _Session extends SessionNotifier {
  @override
  User? build() => User(id: 'u-1', role: _role, name: 'Someone', username: 'someone', passwordHash: 'x', status: 'active');
}

class _Listener extends WifiTillListener {
  _Listener(this.inbox, {this.supported = true});

  @override
  final WifiTillInbox inbox;
  @override
  final bool supported;
  @override
  bool get enabled => true;
  @override
  bool get listening => true;
  @override
  String? get error => null;
  @override
  String? get key => null;
  @override
  List<WifiTillPhoneMessage> get recentMessages => const [];
  @override
  Future<void> startIfEnabled() async {}
  @override
  Future<void> enable() async {}
  @override
  Future<void> disable() async {}
  @override
  Future<void> replaceKey() async {}
  @override
  Future<List<WifiTillAddress>> addresses() async => const [];
  @override
  Future<bool> inboxInUse() async => true;
}

/// The dashboard's warning, on the PC that receives the till phone's messages over the Wi-Fi, of payments that may be made
/// up.
void main() {
  const phone = WifiTillSource(kind: 'key', agent: 'iPhone', address: '192.168.1.23');
  const laptop = WifiTillSource(kind: 'key', agent: 'curl', address: '192.168.1.40');
  late WifiTillInbox inbox;

  setUp(() {
    _role = UserRole.admin;
    inbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
  });

  /// A payment from a laptop, after the shop server confirmed one of the till phone's: one to check.
  Future<void> oneToCheck() async {
    await inbox.ingest('UKJ1ABC2DA Confirmed. You have received Ksh10.00 from A B 0712345678 on 6/12/26 at 10:00 AM',
        sender: 'MPESA', source: phone);
    await inbox.compareWithServer(
        [(code: 'UKJ1ABC2DA', messageReceived: true, amountCents: 1000, at: DateTime.now().toUtc())]);
    await inbox.ingest('UKJ1ABC2DB Confirmed. You have received Ksh900.00 from C D 0712345678 on 6/12/26 at 10:05 AM',
        sender: 'MPESA', source: laptop);
  }

  Future<void> pump(WidgetTester tester, {bool supported = true}) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: WifiTillChecksBanner())),
        GoRoute(path: '/till-phone', builder: (_, _) => const Scaffold(body: Text('Till phone settings'))),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        wifiTillListenerProvider.overrideWithValue(_Listener(inbox, supported: supported)),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('nothing while there is nothing to check', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-checks-banner')), findsNothing);
  });

  testWidgets('the admin sees how many and taps through to them', (tester) async {
    await oneToCheck();
    await pump(tester);
    expect(find.text('1 M-Pesa payment to check'), findsOneWidget);
    expect(find.textContaining('may be made up. Tap to see them.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi-till-checks-banner')));
    await tester.pumpAndSettle();
    expect(find.text('Till phone settings'), findsOneWidget);
  });

  testWidgets('it goes as soon as the owner marked them checked', (tester) async {
    await oneToCheck();
    await pump(tester);
    expect(find.byKey(const Key('wifi-till-checks-banner')), findsOneWidget);
    await inbox.markChecked(['UKJ1ABC2DB']);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-till-checks-banner')), findsNothing);
  });

  testWidgets('anyone else is told to ask the admin, and cannot open them', (tester) async {
    _role = UserRole.cashier;
    await oneToCheck();
    await pump(tester);
    expect(find.textContaining('Ask the shop admin to check them.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi-till-checks-banner')));
    await tester.pumpAndSettle();
    expect(find.text('Till phone settings'), findsNothing);
  });

  testWidgets('where a device cannot receive over the Wi-Fi (the web), nothing', (tester) async {
    await oneToCheck();
    await pump(tester, supported: false);
    expect(find.byKey(const Key('wifi-till-checks-banner')), findsNothing);
  });
}

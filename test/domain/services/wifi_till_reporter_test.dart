import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/data/payments/payment_inbox_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_listener.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_reporter.dart';
import 'package:nexapos_mobile/features/checkout/till_payments_panel.dart' show mergeTillPayments;

class _Listener extends WifiTillListener {
  _Listener(this.inbox);

  @override
  final WifiTillInbox inbox;
  bool inUse = true;

  @override
  bool get supported => true;
  @override
  bool get enabled => inUse;
  @override
  bool get listening => inUse;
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
  Future<bool> inboxInUse() async => inUse;
}

/// The device receiving over the Wi-Fi tells the shop server about codes used while the server could not be asked.
void main() {
  const saleA = '11111111-1111-4111-8111-111111111111';
  const saleB = '22222222-2222-4222-8222-222222222222';
  const paid = 'UKJ1ABC2DE Confirmed. You have received Ksh1,500.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM';
  const paid2 = 'UKJ1ABC2DF Confirmed. You have received Ksh250.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM';

  late WifiTillInbox inbox;
  late _Listener listener;
  late List<Map<String, dynamic>> sent;
  late http.Response Function(Map<String, dynamic> body) answer;
  // The shop server's list of payments (payment_inbox_list): by default it has both messages, for the same amounts.
  late List<Map<String, dynamic>> Function() listed;
  var connected = true;

  WifiTillReporter reporter({DateTime Function()? now}) => WifiTillReporter(
        listener: listener,
        gateway: PaymentInboxGateway(MockClient((request) async {
          final action = request.url.queryParameters['action'];
          if (request.method == 'GET') {
            sent.add({'action': action, 'hours': request.url.queryParameters['hours']});
            return http.Response(jsonEncode({'success': true, 'payments': listed(), 'phones': 1}), 200,
                headers: {'content-type': 'application/json'});
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sent.add({'action': action, ...body});
          return answer(body);
        })),
        loadCredentials: () async => PaystackCredentials(
          baseUrl: connected ? 'https://sync.test/index.php' : '',
          apiKey: connected ? 'device-key' : '',
          currency: 'KES',
          defaultEmail: 'x@y.z',
        ),
        now: now,
      );

  /// What was sent apart from asking for the list.
  List<Map<String, dynamic>> posts() => [for (final s in sent) if (s['action'] != 'payment_inbox_list') s];

  Map<String, dynamic> listedPayment(String code, int cents) => {
        'code': code,
        'message_received': true,
        'amount_cents': cents,
        'received_at': '${DateTime.now().toUtc().toIso8601String().substring(0, 19)}Z',
        'used': null,
      };

  Map<String, dynamic> serverPayment(Map<String, dynamic> body) => {
        'code': body['code'],
        'message_received': false,
        'amount_cents': null,
        'used': {'sale_id': body['sale_id'], 'sale_number': body['sale_number'], 'amount_cents': body['amount_cents']},
      };

  setUp(() async {
    connected = true;
    sent = [];
    inbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
    listener = _Listener(inbox);
    answer = (body) => http.Response(
          jsonEncode({'success': true, 'confirmed': false, 'payment': serverPayment(body), 'released': true}),
          200,
          headers: {'content-type': 'application/json'},
        );
    listed = () => [listedPayment('UKJ1ABC2DE', 150000), listedPayment('UKJ1ABC2DF', 25000)];
    await inbox.ingest(paid, sender: 'MPESA');
    await inbox.ingest(paid2, sender: 'MPESA');
  });

  test('a code used here is told to the server as used on that sale, whatever its message says, then no more', () async {
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
    await reporter().run();
    expect(posts().single, {
      'action': 'payment_inbox_claim',
      'code': 'UKJ1ABC2DE',
      'sale_id': saleA,
      'sale_number': 'S-0001',
      'amount_cents': 150000,
      'require_message': false,
      'accept_amount': true,
    });
    expect(await inbox.waitingToReport(), 0);
    await reporter().run();
    expect(posts(), hasLength(1), reason: 'told once');
  });

  test('the server saying another sale used it: a conflict for the owner', () async {
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
    answer = (_) => http.Response(
          jsonEncode({'success': false, 'reason': 'used', 'message': 'This M-Pesa code was already used on sale S-0042.', 'sale_number': 'S-0042'}),
          409,
          headers: {'content-type': 'application/json'},
        );
    await reporter().run();
    final conflict = (await inbox.conflicts()).single;
    expect((conflict.code, conflict.saleNumber, conflict.otherSaleNumber), ('UKJ1ABC2DE', 'S-0001', 'S-0042'));
    expect(await inbox.waitingToReport(), 0);
  });

  test('no internet, or a device not connected: everything waits for the next run', () async {
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
    await inbox.claim(code: 'UKJ1ABC2DF', saleId: saleB, saleNumber: 'S-0002', amountCents: 25000);
    connected = false;
    await reporter().run();
    expect(sent, isEmpty);
    connected = true;
    final offline = WifiTillReporter(
      listener: listener,
      gateway: PaymentInboxGateway(MockClient((_) async => throw http.ClientException('down'))),
      loadCredentials: () async => const PaystackCredentials(
          baseUrl: 'https://sync.test/index.php', apiKey: 'device-key', currency: 'KES', defaultEmail: 'x@y.z'),
    );
    await offline.run();
    expect(await inbox.waitingToReport(), 2);
    await reporter().run();
    expect(posts().map((s) => s['code']), ['UKJ1ABC2DE', 'UKJ1ABC2DF'], reason: 'oldest first');
    expect(await inbox.waitingToReport(), 0);
  });

  test('a code freed after it was told is freed on the server first, then the new sale is told', () async {
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
    await reporter().run();
    await inbox.release(code: 'UKJ1ABC2DE', saleId: saleA);
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleB, saleNumber: 'S-0002', amountCents: 150000);
    sent.clear();
    await reporter().run();
    expect([for (final s in posts()) (s['action'], s['sale_id'])], [
      ('payment_inbox_release', saleA),
      ('payment_inbox_claim', saleB),
    ]);
    expect(await inbox.pendingReleases(), isEmpty);
  });

  test('a device that never received over the Wi-Fi does nothing at all', () async {
    listener.inUse = false;
    await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
    await reporter().run();
    expect(sent, isEmpty);
  });

  group('looking for every message that came over the Wi-Fi on the shop server', () {
    late DateTime now;
    late WifiTillInbox timed;

    setUp(() async {
      now = DateTime.utc(2026, 12, 6, 10);
      timed = WifiTillInbox(storage: MemoryWifiTillInboxStorage(), now: () => now);
      listener = _Listener(timed);
      await timed.ingest(paid, sender: 'MPESA');
      await timed.ingest(paid2, sender: 'MPESA');
    });

    test('a new message is looked for at once; one the server has for the same amount is confirmed, and then left be',
        () async {
      final run = reporter(now: () => now);
      await run.run();
      expect(sent, [
        {'action': 'payment_inbox_list', 'hours': '1'},
      ]);
      final checks = await timed.checks();
      expect(checks.toCheck, isEmpty);
      expect(checks.serverConfirmedAt, now);
      now = now.add(const Duration(minutes: 10));
      await run.run();
      expect(sent, hasLength(1), reason: 'nothing left to look for');
    });

    test('one the server never gets is flagged; one no longer new is looked for every 5 minutes', () async {
      listed = () => [listedPayment('UKJ1ABC2DF', 25000)];
      final run = reporter(now: () => now);
      await run.run();
      expect(sent, hasLength(1));
      now = now.add(const Duration(seconds: 20));
      await run.run();
      expect(sent, hasLength(1), reason: 'already looked for once: again in 5 minutes');
      now = now.add(const Duration(minutes: 5));
      await run.run();
      expect(sent, hasLength(2));
      expect((await timed.checks()).toCheck, isEmpty, reason: 'the till phone still has time');
      now = DateTime.utc(2026, 12, 6, 10, 30);
      await run.run();
      final check = (await timed.checks()).toCheck.single;
      expect((check.code, check.flags.join()), ('UKJ1ABC2DE', WifiTillFlag.notOnServer));
      expect(check.cameWhileOnline, isTrue);
      expect(timed.toCheck.value, 1);
    });

    test('the server\'s answer to a code reported as used says whether its message got there too', () async {
      listed = () => [];
      await timed.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      answer = (body) => http.Response(
            jsonEncode({
              'success': true,
              'confirmed': true,
              'payment': {...serverPayment(body), 'message_received': true, 'amount_cents': 150000},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
      await reporter(now: () => now).run();
      final checks = await timed.checks();
      expect(checks.serverConfirmedAt, now, reason: 'confirmed by the answer, though the list did not have it');
      expect(checks.toCheck, isEmpty);
      expect((await timed.serverCheckNeeded())?.hours, 1, reason: 'paid2 is still to be found');
    });

    test('no internet: nothing is looked for, nothing flagged', () async {
      final offline = WifiTillReporter(
        listener: listener,
        gateway: PaymentInboxGateway(MockClient((_) async => throw http.ClientException('down'))),
        loadCredentials: () async => const PaystackCredentials(
            baseUrl: 'https://sync.test/index.php', apiKey: 'device-key', currency: 'KES', defaultEmail: 'x@y.z'),
        now: () => now,
      );
      await offline.run();
      now = now.add(const Duration(hours: 3));
      await offline.run();
      expect((await timed.checks()).toCheck, isEmpty);
      expect((await timed.serverCheckNeeded())?.soon, isFalse);
    });
  });

  group('the cart\'s list: the shop server\'s and the Wi-Fi\'s as one', () {
    TillPayment payment(String code, {int minute = 0, String? usedOn, bool archived = false, bool wifi = false}) => TillPayment(
          code: code,
          messageReceived: true,
          receivedAt: DateTime.utc(2026, 12, 6, 10, minute),
          usedOnSaleNumber: usedOn,
          archivedAt: archived ? DateTime.utc(2026, 12, 6, 11) : null,
          payerName: wifi ? 'from wifi' : 'from server',
          viaWifi: wifi,
        );

    test('a code in both is the server\'s; one only over the Wi-Fi is added; newest first', () {
      final merged = mergeTillPayments(
        [payment('UKJ1ABC2DA', minute: 5), payment('UKJ1ABC2DB', minute: 1)],
        [payment('UKJ1ABC2DA', minute: 5, wifi: true), payment('UKJ1ABC2DC', minute: 3, wifi: true)],
      );
      expect([for (final p in merged) (p.code, p.viaWifi)], [
        ('UKJ1ABC2DA', false),
        ('UKJ1ABC2DC', true),
        ('UKJ1ABC2DB', false),
      ]);
    });

    test('used or archived when EITHER says so', () {
      final merged = mergeTillPayments(
        [payment('UKJ1ABC2DA'), payment('UKJ1ABC2DB'), payment('UKJ1ABC2DC', usedOn: 'S-1')],
        [payment('UKJ1ABC2DA', usedOn: 'S-9', wifi: true), payment('UKJ1ABC2DB', archived: true, wifi: true), payment('UKJ1ABC2DC', wifi: true)],
      );
      expect([for (final p in merged) (p.code, p.usedOnSaleNumber, p.isArchived, p.payerName)], [
        ('UKJ1ABC2DA', 'S-9', false, 'from server'),
        ('UKJ1ABC2DB', null, true, 'from server'),
        ('UKJ1ABC2DC', 'S-1', false, 'from server'),
      ]);
    });
  });
}

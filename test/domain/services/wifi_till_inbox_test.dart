import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/payments/payment_inbox_gateway.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';

/// The shop's payment inbox "over the Wi-Fi" keeps the shop server's rules (PaymentInbox.php): the same messages kept or
/// dropped, one sale per code, the same reasons and words.
void main() {
  const paid = 'UKJ1ABC2DE Confirmed. You have received Ksh1,500.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM '
      'New M-PESA balance is Ksh2,000.00.';
  const paid2 = 'UKJ1ABC2DF Confirmed. You have received Ksh250.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM '
      'New M-PESA balance is Ksh2,250.00.';
  const saleA = '11111111-1111-4111-8111-111111111111';
  const saleB = '22222222-2222-4222-8222-222222222222';

  late DateTime now;
  late MemoryWifiTillInboxStorage storage;
  late WifiTillInbox inbox;

  setUp(() {
    now = DateTime.utc(2026, 12, 6, 10, 16, 5, 700);
    storage = MemoryWifiTillInboxStorage();
    inbox = WifiTillInbox(storage: storage, now: () => now);
  });

  Future<Object?> refusal(Future<Object?> Function() action) async {
    try {
      await action();
    } on WifiTillRefusal catch (refused) {
      return refused;
    }
    return null;
  }

  group('the till phone passing a message on', () {
    test('a payment received is kept once; the same message again is not kept twice', () async {
      expect(await inbox.ingest(paid, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
      expect(await inbox.ingest(paid, sender: 'MPESA'), (recorded: false, reason: 'already_have_it'));
      final list = await inbox.list();
      expect(list, hasLength(1));
      final payment = TillPayment.fromJson(list.single);
      expect(payment.code, 'UKJ1ABC2DE');
      expect(payment.amount, const Money(150000));
      expect(payment.payerName, 'JOHN DOE');
      expect(payment.messageReceived, isTrue);
      expect(payment.viaWifi, isTrue);
      expect(payment.receivedAt, DateTime.utc(2026, 12, 6, 10, 16, 5));
      expect(list.single['received_at'], '2026-12-06T10:16:05Z');
      expect(list.single['message'], isNot(contains('2,000.00')), reason: 'the balance never stays');
      expect(inbox.lastMessageReason, 'already_have_it');
    });

    test('anything but a payment received is dropped unread', () async {
      expect(await inbox.ingest('Your M-PESA balance is Ksh2,000.00', sender: 'MPESA'),
          (recorded: false, reason: 'not_a_payment'));
      expect(await inbox.ingest('SJK1ABC2DE Confirmed. Ksh500.00 sent to JANE DOE 0712345678 on 17/11/26 at 12:47 PM.',
          sender: 'MPESA'), (recorded: false, reason: 'not_a_payment'));
      expect(await inbox.list(), isEmpty);
      // Only the sender check (switched on by the first sender) was kept.
      expect(jsonDecode(storage.data!), {'version': 1, 'sender_seen': true, 'next_order': 1, 'rows': [], 'online_releases': []});
    });

    test('a message from a person is refused, and once a sender came, one without is refused too', () async {
      expect(inbox.senderCheck, isFalse);
      expect(await inbox.ingest(paid), (recorded: true, reason: 'recorded'), reason: 'no sender yet: works as before');
      expect(await inbox.ingest(paid2, sender: '+254 712 345 678'), (recorded: false, reason: 'from_a_person'));
      expect(inbox.senderCheck, isTrue);
      expect(await inbox.ingest(paid2), (recorded: false, reason: 'no_sender'));
      // The message itself in "sender" is no sender.
      expect(await inbox.ingest(paid2, sender: paid2), (recorded: false, reason: 'no_sender'));
      expect(await inbox.ingest(paid2, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
      // The check stays on for good (kept with the inbox).
      final again = WifiTillInbox(storage: storage, now: () => now);
      expect(await again.ingest('UKJ1ABC2DG Confirmed. You have received Ksh5.00 from A B 0700000000 on 6/12/26 at 1:00 PM'),
          (recorded: false, reason: 'no_sender'));
    });

    test('more than 600 messages in an hour are refused; a new hour starts again', () async {
      for (var i = 0; i < WifiTillInbox.hourlyLimit; i++) {
        await inbox.ingest('hello $i', sender: 'MPESA');
      }
      final refused = await refusal(() => inbox.ingest(paid, sender: 'MPESA')) as WifiTillRefusal;
      expect((refused.status, refused.reason), (429, 'too_many'));
      now = now.add(const Duration(hours: 1, seconds: 1));
      expect(await inbox.ingest(paid, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
    });

    test('a text longer than an SMS can be is refused', () async {
      final refused = await refusal(() => inbox.ingest('x' * 1601, sender: 'MPESA')) as WifiTillRefusal;
      expect((refused.status, refused.reason), (422, 'too_long'));
    });
  });

  group('using a code on a sale', () {
    setUp(() async {
      await inbox.ingest(paid, sender: 'MPESA');
    });

    test('one sale only: the same sale again is told yes again, another sale is refused with its number', () async {
      final first = await inbox.claim(code: 'ukj1 abc2-de', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      expect(first['confirmed'], isTrue);
      expect(TillPayment.fromJson(first['payment'] as Map<String, dynamic>).usedOnSaleNumber, 'S-0001');
      final again = await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      expect(again['confirmed'], isTrue);
      final refused = await refusal(
        () => inbox.claim(code: 'UKJ1ABC2DE', saleId: saleB, saleNumber: 'S-0002', amountCents: 150000),
      ) as WifiTillRefusal;
      expect((refused.status, refused.reason), (409, 'used'));
      expect(refused.message, 'This M-Pesa code was already used on sale S-0001.');
      expect(refused.details['sale_number'], 'S-0001');
    });

    test('a code whose message has not arrived is refused when the message is required', () async {
      final refused = await refusal(
        () => inbox.claim(code: 'UKJ1ABC2DF', saleId: saleA, saleNumber: 'S-0001', amountCents: 25000),
      ) as WifiTillRefusal;
      expect((refused.status, refused.reason), (404, 'not_received'));
    });

    test('without the message required the code is taken on the till\'s word, and its message confirms it later', () async {
      final typed = await inbox.claim(
          code: 'UKJ1ABC2DF', saleId: saleA, saleNumber: 'S-0001', amountCents: 25000, requireMessage: false);
      expect(typed['confirmed'], isFalse);
      expect(await inbox.ingest(paid2, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
      final row = (await inbox.list()).firstWhere((p) => p['code'] == 'UKJ1ABC2DF');
      expect(row['message_received'], isTrue);
      expect((row['used'] as Map)['sale_number'], 'S-0001');
      expect(row['amount_cents'], 25000);
    });

    test('another amount: refused with what was paid, unless the cashier goes ahead', () async {
      final refused = await refusal(
        () => inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 100000),
      ) as WifiTillRefusal;
      expect((refused.reason, refused.details['amount_cents']), ('amount_differs', 150000));
      final ok = await inbox.claim(
          code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 100000, acceptAmount: true);
      expect(ok['confirmed'], isTrue);
    });

    test('a code that is no code, and a sale without its details, are refused', () async {
      final badCode = await refusal(
        () => inbox.claim(code: 'hello', saleId: saleA, saleNumber: 'S-0001', amountCents: 100),
      ) as WifiTillRefusal;
      expect((badCode.status, badCode.reason), (422, 'bad_code'));
      for (final (saleId, number, cents) in [('not-a-uuid', 'S-1', 100), (saleA, ' ', 100), (saleA, 'S-1', 0)]) {
        final refused = await refusal(
          () => inbox.claim(code: 'UKJ1ABC2DE', saleId: saleId, saleNumber: number, amountCents: cents),
        ) as WifiTillRefusal;
        expect(refused.reason, 'bad_request');
      }
    });

    test('a freed code can be used again; a code only typed is forgotten when freed', () async {
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      expect(await inbox.release(code: 'UKJ1ABC2DE', saleId: saleB), isFalse, reason: 'another sale cannot free it');
      expect(await inbox.release(code: 'UKJ1ABC2DE', saleId: saleA), isTrue);
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleB, saleNumber: 'S-0002', amountCents: 150000);

      await inbox.claim(code: 'UKJ1ABC2DG', saleId: saleA, saleNumber: 'S-0001', amountCents: 500, requireMessage: false);
      expect(await inbox.release(code: 'UKJ1ABC2DG', saleId: saleA), isTrue);
      expect((await inbox.list()).where((p) => p['code'] == 'UKJ1ABC2DG'), isEmpty);
    });

    test('archived: no longer suggested, still listed, and suggested again on request', () async {
      final archived = await inbox.archive(code: 'UKJ1ABC2DE');
      expect(TillPayment.fromJson(archived!).isArchived, isTrue);
      now = now.add(const Duration(minutes: 1));
      final twice = await inbox.archive(code: 'UKJ1ABC2DE');
      expect(twice!['archived_at'], archived['archived_at'], reason: 'archiving twice keeps the first time');
      expect(TillPayment.fromJson((await inbox.list()).single).isArchived, isTrue);
      final back = await inbox.archive(code: 'UKJ1ABC2DE', archived: false);
      expect(TillPayment.fromJson(back!).isArchived, isFalse);
      expect(await inbox.archive(code: 'UKJ1ABC2DF'), isNull, reason: 'no message for that code');
    });
  });

  group('the list', () {
    test('newest first, the last hours asked for only (1 to 72)', () async {
      await inbox.ingest(paid, sender: 'MPESA');
      now = now.add(const Duration(minutes: 5));
      await inbox.ingest(paid2, sender: 'MPESA');
      expect([for (final p in await inbox.list()) p['code']], ['UKJ1ABC2DF', 'UKJ1ABC2DE']);
      now = now.add(const Duration(hours: 1, minutes: 2));
      expect([for (final p in await inbox.list(hours: 1)) p['code']], isEmpty);
      expect(await inbox.list(hours: 0), isEmpty, reason: '0 is taken as 1');
      expect(await inbox.list(hours: 2), hasLength(2));
    });

    test('kept for 14 days, except a code the shop server has not been told about yet', () async {
      await inbox.ingest(paid, sender: 'MPESA');
      await inbox.ingest(paid2, sender: 'MPESA');
      await inbox.claim(code: 'UKJ1ABC2DF', saleId: saleA, saleNumber: 'S-0001', amountCents: 25000);
      now = now.add(const Duration(days: 15));
      // Anything written prunes.
      await inbox.ingest('UKJ1ABC2DH Confirmed. You have received Ksh7.00 from C D 0711111111 on 21/12/26 at 9:00 AM',
          sender: 'MPESA');
      final kept = jsonDecode(storage.data!) as Map<String, dynamic>;
      expect([for (final row in kept['rows'] as List) row['code']], unorderedEquals(['UKJ1ABC2DF', 'UKJ1ABC2DH']));
    });
  });

  group('telling the shop server', () {
    setUp(() async {
      await inbox.ingest(paid, sender: 'MPESA');
      await inbox.ingest(paid2, sender: 'MPESA');
    });

    test('a code used here waits to be reported; reported, it no longer does', () async {
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      expect(await inbox.pendingReports(),
          [(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000)]);
      expect(await inbox.waitingToReport(), 1);
      await inbox.reported(code: 'UKJ1ABC2DE', saleId: saleA);
      expect(await inbox.pendingReports(), isEmpty);
      expect(await inbox.conflicts(), isEmpty);
    });

    test('a code the till already used on the server is recorded here but never reported', () async {
      await inbox.claim(
        code: 'UKJ1ABC2DE',
        saleId: saleA,
        saleNumber: 'S-0001',
        amountCents: 150000,
        requireMessage: false,
        acceptAmount: true,
        alreadyOnline: true,
      );
      expect(await inbox.pendingReports(), isEmpty);
      final refused = await refusal(
        () => inbox.claim(code: 'UKJ1ABC2DE', saleId: saleB, saleNumber: 'S-0002', amountCents: 150000),
      ) as WifiTillRefusal;
      expect(refused.reason, 'used');
    });

    test('the server saying another sale used it first is a conflict for the owner', () async {
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      await inbox.reported(code: 'UKJ1ABC2DE', saleId: saleA, usedOnSale: 'S-0099');
      expect(await inbox.pendingReports(), isEmpty);
      final conflicts = await inbox.conflicts();
      expect(conflicts.single.code, 'UKJ1ABC2DE');
      expect(conflicts.single.saleNumber, 'S-0001');
      expect(conflicts.single.otherSaleNumber, 'S-0099');
      expect(conflicts.single.amountCents, 150000);
    });

    test('a code freed after it was reported is freed on the server too', () async {
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      await inbox.release(code: 'UKJ1ABC2DE', saleId: saleA);
      expect(await inbox.pendingReleases(), isEmpty, reason: 'never reported: nothing to free there');
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      await inbox.reported(code: 'UKJ1ABC2DE', saleId: saleA);
      await inbox.release(code: 'UKJ1ABC2DE', saleId: saleA);
      expect(await inbox.pendingReleases(), [(code: 'UKJ1ABC2DE', saleId: saleA)]);
      await inbox.releaseReported(code: 'UKJ1ABC2DE', saleId: saleA);
      expect(await inbox.pendingReleases(), isEmpty);
    });
  });

  group('kept between runs', () {
    test('payments, uses, the sender check and what waits to be reported survive a restart', () async {
      await inbox.ingest(paid, sender: 'MPESA');
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      final again = WifiTillInbox(storage: storage, now: () => now);
      expect(again.senderCheck, isFalse, reason: 'not read until first used');
      expect(await again.pendingReports(), hasLength(1));
      expect(again.senderCheck, isTrue);
      final refused = await refusal(
        () => again.claim(code: 'UKJ1ABC2DE', saleId: saleB, saleNumber: 'S-0002', amountCents: 150000),
      ) as WifiTillRefusal;
      expect(refused.reason, 'used');
      expect(await again.ingest(paid2, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
      expect([for (final p in await again.list()) p['code']], ['UKJ1ABC2DF', 'UKJ1ABC2DE'],
          reason: 'the order rows were added in goes on');
    });

    test('a file that cannot be read is kept aside, and the inbox starts empty', () async {
      storage.data = '{not json';
      final broken = WifiTillInbox(storage: storage, now: () => now);
      expect(await broken.list(), isEmpty);
      expect(storage.unreadable, '{not json');
      expect(await broken.ingest(paid, sender: 'MPESA'), (recorded: true, reason: 'recorded'));
    });
  });

  group('a till asking (handle)', () {
    test('list, claim, release and archive answer in the server\'s shape', () async {
      await inbox.ingest(paid, sender: 'MPESA');
      final list = await inbox.handle({'op': 'list', 'hours': 6});
      expect(list['ok'], isTrue);
      expect(list['sender_check'], isTrue);
      expect((list['payments'] as List).single['code'], 'UKJ1ABC2DE');

      final claim = await inbox.handle({
        'op': 'claim',
        'code': 'UKJ1ABC2DE',
        'sale_id': saleA,
        'sale_number': 'S-0001',
        'amount_cents': 150000,
        'require_message': true,
      });
      expect(claim['ok'], isTrue);
      expect(claim['confirmed'], isTrue);

      final used = await inbox.handle({
        'op': 'claim',
        'code': 'UKJ1ABC2DE',
        'sale_id': saleB,
        'sale_number': 'S-0002',
        'amount_cents': 150000,
      });
      expect(used, {
        'ok': false,
        'reason': 'used',
        'message': 'This M-Pesa code was already used on sale S-0001.',
        'sale_number': 'S-0001',
        'used_at': '2026-12-06T10:16:05Z',
      });

      expect(await inbox.handle({'op': 'release', 'code': 'UKJ1ABC2DE', 'sale_id': saleA}), {'ok': true, 'released': true});
      expect((await inbox.handle({'op': 'archive', 'code': 'UKJ1ABC2DE'}))['ok'], isTrue);
      expect((await inbox.handle({'op': 'archive', 'code': 'UKJ1ABC2DF'}))['reason'], 'not_found');
      expect((await inbox.handle({'op': 'drop_everything'}))['reason'], 'bad_request');
      expect((await inbox.handle({'op': 'claim', 'code': 'UKJ1ABC2DE', 'sale_id': saleA}))['reason'], 'bad_request');
    });
  });
}

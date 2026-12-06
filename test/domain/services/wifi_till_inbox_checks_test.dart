import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/data/payments/payment_inbox_gateway.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';

/// Made-up messages: whoever has the Wi-Fi key could send the PC a payment nobody paid. The till phone passes every message
/// to the shop server too, so the server is the witness; what does not add up is flagged for the owner.
void main() {
  const paid = 'UKJ1ABC2DE Confirmed. You have received Ksh1,500.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM';
  const paid2 = 'UKJ1ABC2DF Confirmed. You have received Ksh250.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM';
  const paid3 = 'UKJ1ABC2DG Confirmed. You have received Ksh40.00 from AMOS KIP 0733000222 on 6/12/26 at 10:25 AM';
  const saleA = '11111111-1111-4111-8111-111111111111';
  const phone = WifiTillSource(kind: 'key', agent: 'iPhone', address: '192.168.1.23');
  const laptop = WifiTillSource(kind: 'key', agent: 'curl', address: '192.168.1.40');
  const phoneElsewhere = WifiTillSource(kind: 'key', agent: 'iPhone', address: '192.168.1.77');

  final start = DateTime.utc(2026, 12, 6, 10);
  late DateTime now;
  late MemoryWifiTillInboxStorage storage;
  late WifiTillInbox inbox;

  setUp(() {
    now = start;
    storage = MemoryWifiTillInboxStorage();
    inbox = WifiTillInbox(storage: storage, now: () => now);
  });

  void at(Duration later) => now = start.add(later);

  /// One of the shop server's payments; its message came at [when] (now by default).
  WifiTillServerPayment server(String code, int? cents, {bool received = true, DateTime? when}) =>
      (code: code, messageReceived: received, amountCents: cents, at: when ?? now);

  /// The shop server confirms one message: from then on it counts as the witness.
  Future<void> serverIsWitness() async {
    await inbox.ingest(paid3, sender: 'MPESA', source: phone);
    await inbox.compareWithServer([server('UKJ1ABC2DG', 4000)]);
  }

  Future<List<String>> flagsOf(String code) async {
    final checks = await inbox.checks();
    return [for (final check in checks.toCheck) if (check.code == code) ...check.flags];
  }

  Future<Object?> refusal(Future<Object?> Function() action) async {
    try {
      await action();
    } on WifiTillRefusal catch (refused) {
      return refused;
    }
    return null;
  }

  group('the shop server as the witness', () {
    test('a message the server has too, for the same amount, is confirmed: nothing to check, never asked about again',
        () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      expect(await inbox.serverCheckNeeded(), (hours: 1, soon: true));
      at(const Duration(seconds: 20));
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000)]);
      final checks = await inbox.checks();
      expect(checks.toCheck, isEmpty);
      expect(checks.serverConfirmedAt, now);
      expect(await inbox.serverCheckNeeded(), isNull);
      expect(inbox.toCheck.value, 0);
    });

    test('the server has it for ANOTHER amount: flagged with the server\'s amount, for good', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.compareWithServer([server('UKJ1ABC2DE', 15000)]);
      final check = (await inbox.checks()).toCheck.single;
      expect(check.flags, [WifiTillFlag.differsOnServer]);
      expect((check.amountCents, check.serverAmountCents), (150000, 15000));
      expect(await inbox.serverCheckNeeded(), isNull, reason: 'the server never changes a message it has');
      expect(inbox.toCheck.value, 1);
    });

    test('an amount that could not be read on either side is no difference', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.compareWithServer([server('UKJ1ABC2DE', null)]);
      expect((await inbox.checks()).toCheck, isEmpty);
    });

    test('came while the server could be reached, never got there: flagged after 30 minutes, then confirmed if it comes',
        () async {
      await serverIsWitness();
      at(const Duration(minutes: 1));
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      at(const Duration(minutes: 1, seconds: 20));
      await inbox.compareWithServer([server('UKJ1ABC2DG', 4000)]);
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty);
      at(const Duration(minutes: 30, seconds: 59));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty, reason: 'the phone still has time');
      at(const Duration(minutes: 31));
      await inbox.compareWithServer([]);
      final check = (await inbox.checks()).toCheck.single;
      expect(check.flags, [WifiTillFlag.notOnServer]);
      expect(check.cameWhileOnline, isTrue);
      expect(inbox.toCheck.value, 1);
      expect(await inbox.serverCheckNeeded(), isNotNull, reason: 'looked for again');

      // The till phone passed it on after all.
      at(const Duration(hours: 2));
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000)]);
      expect((await inbox.checks()).toCheck, isEmpty);
      expect(inbox.toCheck.value, 0);
    });

    test('came while the internet was down: waited for as long again as the server could not be reached', () async {
      await serverIsWitness();
      at(const Duration(minutes: 1));
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      // The internet is back after two hours.
      at(const Duration(hours: 2, minutes: 1));
      await inbox.compareWithServer([]);
      at(const Duration(hours: 4, minutes: 10));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty);
      at(const Duration(hours: 4, minutes: 11));
      await inbox.compareWithServer([]);
      final check = (await inbox.checks()).toCheck.single;
      expect(check.flags, [WifiTillFlag.notOnServer]);
      expect(check.cameWhileOnline, isFalse);
    });

    test('never waited longer than 6 hours, nor less than 30 minutes', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.ingest(paid2, sender: 'MPESA', source: phone);
      // paid: first asked about 10 hours later.
      at(const Duration(hours: 10));
      await inbox.compareWithServer([server('UKJ1ABC2DF', 25000)]);
      at(const Duration(hours: 15, minutes: 59));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty);
      at(const Duration(hours: 16));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DE'), [WifiTillFlag.notOnServer]);

      // Asked about 5 minutes after it came (not "while online"): still 30 minutes from then.
      at(const Duration(hours: 20));
      await inbox.ingest('UKJ1ABC2DH Confirmed. You have received Ksh7.00 from C D 0711111111 on 6/12/26 at 8:00 PM',
          sender: 'MPESA', source: phone);
      at(const Duration(hours: 20, minutes: 5));
      await inbox.compareWithServer([]);
      at(const Duration(hours: 20, minutes: 34));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DH'), isEmpty);
      at(const Duration(hours: 20, minutes: 35));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DH'), [WifiTillFlag.notOnServer]);
    });

    test('a server that never confirmed anything is no witness: nothing flagged, and the owner is told', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      at(const Duration(seconds: 20));
      await inbox.compareWithServer([]);
      expect((await inbox.checks()).serverNeverConfirmed, isFalse, reason: 'too early to tell');
      at(const Duration(hours: 3));
      await inbox.compareWithServer([]);
      final checks = await inbox.checks();
      expect(checks.toCheck, isEmpty);
      expect(checks.serverNeverConfirmed, isTrue);
    });

    test('a witness for 72 hours after it last confirmed a message', () async {
      await serverIsWitness();
      at(const Duration(hours: 73));
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      at(const Duration(hours: 73, seconds: 20));
      await inbox.compareWithServer([]);
      at(const Duration(hours: 75));
      await inbox.compareWithServer([]);
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty);
    });

    test('a full list (200 payments) says nothing of messages older than it reaches', () async {
      await serverIsWitness();
      at(const Duration(minutes: 1));
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      at(const Duration(hours: 4));
      await inbox.ingest(paid2, sender: 'MPESA', source: phone);
      at(const Duration(hours: 4, seconds: 20));
      // The oldest the server listed came at 2:30: paid (0:01) is beyond its reach (with an hour to spare for the two
      // clocks), paid2 (4:00) is not.
      await inbox.compareWithServer(
        [server('UKJ1ABC2DX', 100, when: start.add(const Duration(hours: 2, minutes: 30)))],
        full: true,
      );
      at(const Duration(hours: 5));
      await inbox.compareWithServer(
        [server('UKJ1ABC2DX', 100, when: start.add(const Duration(hours: 2, minutes: 30)))],
        full: true,
      );
      expect(await flagsOf('UKJ1ABC2DE'), isEmpty);
      expect(await flagsOf('UKJ1ABC2DF'), [WifiTillFlag.notOnServer]);
    });

    test('one payment the server sent back confirms it; the codes it does not name are not taken as missing', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.ingest(paid2, sender: 'MPESA', source: phone);
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000)], partial: true);
      at(const Duration(hours: 7));
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000)], partial: true);
      expect((await inbox.checks()).toCheck, isEmpty);
      expect(await inbox.serverCheckNeeded(), (hours: 8, soon: false), reason: 'paid2 is still to be looked for');
      // A code used on the server with no message there yet is no confirmation.
      await inbox.compareWithServer([server('UKJ1ABC2DF', 25000, received: false)], partial: true);
      expect(await inbox.serverCheckNeeded(), isNotNull);
    });

    test('the list asked for reaches back to the oldest message still to be looked for, 72 hours at most', () async {
      expect(await inbox.serverCheckNeeded(), isNull);
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      expect(await inbox.serverCheckNeeded(), (hours: 1, soon: true));
      at(const Duration(minutes: 9));
      expect(await inbox.serverCheckNeeded(), (hours: 2, soon: true));
      at(const Duration(minutes: 10));
      expect(await inbox.serverCheckNeeded(), (hours: 2, soon: false), reason: 'no longer new');
      at(const Duration(hours: 30));
      expect(await inbox.serverCheckNeeded(), (hours: 31, soon: false));
      at(const Duration(hours: 71, minutes: 30));
      expect(await inbox.serverCheckNeeded(), (hours: 72, soon: false));
      at(const Duration(hours: 72, minutes: 1));
      expect(await inbox.serverCheckNeeded(), isNull, reason: 'beyond what the server lists');
    });

    test('three messages in a row the server never got: the till phone may no longer pass them on', () async {
      await serverIsWitness();
      for (final (i, text) in [paid, paid2].indexed) {
        at(Duration(minutes: 1 + i));
        await inbox.ingest(text, sender: 'MPESA', source: phone);
        await inbox.compareWithServer([]);
      }
      at(const Duration(minutes: 3));
      await inbox.ingest('UKJ1ABC2DH Confirmed. You have received Ksh7.00 from C D 0711111111 on 6/12/26 at 10:03 AM',
          sender: 'MPESA', source: phone);
      await inbox.compareWithServer([]);
      at(const Duration(hours: 1));
      await inbox.compareWithServer([]);
      expect((await inbox.checks()).notOnServerInARow, 3);
      expect(inbox.toCheck.value, 3);
    });
  });

  group('the way a message came', () {
    test('the way of messages the server confirmed is learnt; one that comes another way is flagged until confirmed',
        () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: laptop);
      final check = (await inbox.checks()).toCheck.single;
      expect(check.code, 'UKJ1ABC2DE');
      expect(check.flags, [WifiTillFlag.otherDevice]);
      expect(check.source, laptop);
      expect(check.usualSources, [phone]);
      // The tills see it too.
      final listed = TillPayment.fromJson((await inbox.list()).firstWhere((p) => p['code'] == 'UKJ1ABC2DE'));
      expect(listed.wifiFlags, [WifiTillFlag.otherDevice]);
      expect(TillPayment.fromJson((await inbox.list()).firstWhere((p) => p['code'] == 'UKJ1ABC2DG')).wifiFlags, isEmpty);

      // The same program from another address is flagged too.
      await inbox.ingest(paid2, sender: 'MPESA', source: phoneElsewhere);
      expect(await flagsOf('UKJ1ABC2DF'), [WifiTillFlag.otherDevice]);

      // The server got them after all: confirmed, and their ways learnt.
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000), server('UKJ1ABC2DF', 25000)]);
      expect((await inbox.checks()).toCheck, isEmpty);
      expect(inbox.toCheck.value, 0);
    });

    test('nothing is flagged for its way before any message was confirmed', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: laptop);
      expect((await inbox.checks()).toCheck, isEmpty);
    });

    test('a copy of a real message sent long after teaches nothing: its way is not learnt', () async {
      await inbox.ingest(paid3, sender: 'MPESA', source: laptop);
      // The server got that message an hour before this device did.
      await inbox.compareWithServer([server('UKJ1ABC2DG', 4000, when: start.subtract(const Duration(hours: 1)))]);
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.ingest(paid2, sender: 'MPESA', source: laptop);
      expect((await inbox.checks()).toCheck, isEmpty, reason: 'no usual way known yet');
      expect((await inbox.checks()).serverConfirmedAt, isNotNull, reason: 'it is a witness all the same');
    });

    test('a message kept before 2.1.4 (no way known) is never flagged for its way', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA');
      expect((await inbox.checks()).toCheck, isEmpty);
    });
  });

  group('a second message with the same code', () {
    test('for another amount: flagged with what it said and how it came; the first message stays', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      final again = await inbox.ingest(
        'UKJ1ABC2DE Confirmed. You have received Ksh15,000.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA',
        source: laptop,
      );
      expect(again, (recorded: false, reason: 'already_have_it'));
      final check = (await inbox.checks()).toCheck.single;
      expect(check.flags, [WifiTillFlag.secondMessage]);
      expect((check.amountCents, check.secondAmountCents, check.secondSource), (150000, 1500000, laptop));
      expect(TillPayment.fromJson((await inbox.list()).single).amount?.cents, 150000);
    });

    test('the same message twice, or another message about the same payment (same amount), is nothing', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.ingest('UKJ1ABC2DE Confirmed. You have received Ksh1,500.00 from J. DOE 254712***678 on 6/12/26 at 10:15 AM',
          sender: 'MPESA', source: phone);
      expect((await inbox.checks()).toCheck, isEmpty);
    });
  });

  group('the owner checked it', () {
    test('its flags no longer show, anywhere; a NEW flag shows again', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: laptop);
      expect(inbox.toCheck.value, 1);
      await inbox.markChecked(['UKJ1ABC2DE']);
      expect((await inbox.checks()).toCheck, isEmpty);
      expect(inbox.toCheck.value, 0);
      expect(TillPayment.fromJson((await inbox.list()).firstWhere((p) => p['code'] == 'UKJ1ABC2DE')).wifiFlags, isEmpty);

      await inbox.ingest(
        'UKJ1ABC2DE Confirmed. You have received Ksh9,000.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA',
        source: laptop,
      );
      expect(await flagsOf('UKJ1ABC2DE'), [WifiTillFlag.secondMessage]);
      expect(inbox.toCheck.value, 1);
    });

    test('a code that is not there is passed over', () async {
      await inbox.markChecked(['UKJ1ABC2DZ']);
      expect((await inbox.checks()).toCheck, isEmpty);
    });
  });

  group('a till that can reach the shop server', () {
    Future<WifiTillRefusal?> claimAfterServer({bool serverNotReceived = true}) async => await refusal(
          () => inbox.claim(
            code: 'UKJ1ABC2DE',
            saleId: saleA,
            saleNumber: 'S-0001',
            amountCents: 150000,
            serverNotReceived: serverNotReceived,
          ),
        ) as WifiTillRefusal?;

    test('is refused a message only this device has, while the server gets the till phone\'s messages', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      final refused = await claimAfterServer();
      expect(refused?.reason, 'not_on_server');
      expect(refused?.status, 409);
      expect(TillPayment.fromJson((await inbox.list()).firstWhere((p) => p['code'] == 'UKJ1ABC2DE')).isUsed, isFalse);
      // The same through a till's request over the LAN.
      final answer = await inbox.handle({
        'op': 'claim',
        'code': 'UKJ1ABC2DE',
        'sale_id': saleA,
        'sale_number': 'S-0001',
        'amount_cents': 150000,
        'server_not_received': true,
      });
      expect((answer['ok'], answer['reason']), (false, 'not_on_server'));
      // A till without internet (it did not ask the server) is not.
      expect(await claimAfterServer(serverNotReceived: false), isNull);
    });

    test('is not refused one the server confirmed, nor when the server is no witness', () async {
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      expect(await claimAfterServer(), isNull, reason: 'the server never confirmed a message: as before');
      await inbox.release(code: 'UKJ1ABC2DE', saleId: saleA);
      await inbox.compareWithServer([server('UKJ1ABC2DE', 150000)]);
      expect(await claimAfterServer(), isNull);
    });

    test('a code already used on that sale is still told yes, on another sale still "used"', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: phone);
      await inbox.claim(code: 'UKJ1ABC2DE', saleId: saleA, saleNumber: 'S-0001', amountCents: 150000);
      expect(await claimAfterServer(), isNull);
      final other = await refusal(() => inbox.claim(
            code: 'UKJ1ABC2DE',
            saleId: '22222222-2222-4222-8222-222222222222',
            saleNumber: 'S-0002',
            amountCents: 150000,
            serverNotReceived: true,
          )) as WifiTillRefusal;
      expect(other.reason, 'used');
    });
  });

  group('kept between runs', () {
    test('the way, the server\'s word, the second message and what the owner checked survive a restart', () async {
      await serverIsWitness();
      await inbox.ingest(paid, sender: 'MPESA', source: laptop);
      await inbox.ingest(paid2, sender: 'MPESA', source: phone);
      await inbox.compareWithServer([server('UKJ1ABC2DF', 2500)]);
      await inbox.ingest(
        'UKJ1ABC2DF Confirmed. You have received Ksh9.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM',
        sender: 'MPESA',
        source: laptop,
      );
      await inbox.markChecked(['UKJ1ABC2DE']);
      final before = await inbox.checks();

      final again = WifiTillInbox(storage: storage, now: () => now);
      final after = await again.checks();
      expect(before.serverConfirmedAt, start);
      expect(after.serverConfirmedAt, start);
      expect([for (final c in after.toCheck) (c.code, c.flags.join(' '), c.serverAmountCents, c.secondAmountCents, c.secondSource)], [
        ('UKJ1ABC2DF', '${WifiTillFlag.differsOnServer} ${WifiTillFlag.secondMessage}', 2500, 900, laptop),
      ]);
      expect(again.toCheck.value, 1);
      // The usual way is remembered: a new message from the laptop is flagged.
      await again.ingest('UKJ1ABC2DH Confirmed. You have received Ksh7.00 from C D 0711111111 on 6/12/26 at 10:30 AM',
          sender: 'MPESA', source: laptop);
      expect([for (final c in (await again.checks()).toCheck) c.code], containsAll(['UKJ1ABC2DH', 'UKJ1ABC2DF']));

      final json = jsonDecode(storage.data!) as Map<String, dynamic>;
      expect(json['version'], 1, reason: 'older apps still read it');
      expect(json['usual_sources'], [
        {'source': phone.toJson(), 'at': '2026-12-06T10:00:00Z'},
      ]);
      final row = (json['rows'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['code'] == 'UKJ1ABC2DE');
      expect(row['source'], laptop.toJson());
      expect(row['checked_flags'], [WifiTillFlag.otherDevice]);
    });

    test('a file from 2.1.3 reads as before: its messages still to be looked for on the server', () async {
      storage.data = jsonEncode({
        'version': 1,
        'sender_seen': true,
        'next_order': 2,
        'rows': [
          {
            'code': 'UKJ1ABC2DE',
            'order': 1,
            'amount_cents': 150000,
            'payer_name': 'JOHN DOE',
            'received_at': '2026-12-06T09:59:00Z',
            'online': 'none',
          },
        ],
        'online_releases': [],
      });
      final old = WifiTillInbox(storage: storage, now: () => now);
      expect((await old.checks()).toCheck, isEmpty);
      expect(await old.serverCheckNeeded(), (hours: 2, soon: true));
      expect(old.toCheck.value, 0);
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/domain/services/mpesa_sms.dart';

/// The app's copy of the M-Pesa reader must read every message exactly as the shop server's reader does: the corpus
/// (tool/mpesa_sms_corpus) holds thousands of messages - the server's own test messages and variations of them - with
/// what the PHP reader made of each.
void main() {
  final corpus = jsonDecode(File('test/fixtures/mpesa_sms_corpus.json').readAsStringSync()) as Map<String, dynamic>;
  final messages = (corpus['messages'] as List).cast<Map<String, dynamic>>();
  final senders = (corpus['senders'] as List).cast<Map<String, dynamic>>();

  test('the corpus is the big one (not an empty or cut file)', () {
    expect(messages.length, greaterThan(3500));
    expect(messages.where((m) => m['payment'] != null).length, greaterThan(2000));
    expect(messages.where((m) => m['payment'] == null).length, greaterThan(800));
    for (final kind in ['received', 'jumbe', 'bank']) {
      expect(messages.where((m) => (m['payment'] as Map?)?['kind'] == kind).length, greaterThan(200), reason: kind);
    }
  });

  test('every message is read as the server reads it', () {
    final wrong = <String>[];
    for (final m in messages) {
      final text = m['text'] as String;
      final expected = m['payment'] as Map<String, dynamic>?;
      final actual = MpesaSms.parse(text)?.toJson();
      if (jsonEncode(actual) != jsonEncode(expected)) {
        wrong.add('${jsonEncode(text)}\n  server: ${jsonEncode(expected)}\n  app:    ${jsonEncode(actual)}');
      }
    }
    expect(wrong, isEmpty, reason: '${wrong.length} of ${messages.length} differ. First ones:\n${wrong.take(8).join('\n')}');
  });

  test('a sender is a person exactly when the server says so', () {
    for (final s in senders) {
      expect(MpesaSms.fromPerson(s['sender'] as String), s['person'], reason: jsonEncode(s['sender']));
    }
  });

  test('the server\'s own examples, spelled out', () {
    final personal = MpesaSms.parse('SJK1ABC2DE Confirmed.You have received Ksh1,500.00 from JOHN DOE 0712345678 on 17/11/26 '
        'at 12:47 PM  New M-PESA balance is Ksh2,000.00. Transaction cost, Ksh0.00.')!;
    expect(personal.code, 'SJK1ABC2DE');
    expect(personal.kind, 'received');
    expect(personal.amountCents, 150000);
    expect(personal.payerName, 'JOHN DOE');
    expect(personal.payerPhone, '0712345678');
    expect(personal.paidAtText, '17/11/26 12:47 PM');
    expect(personal.message, contains('balance is Ksh ***'));
    expect(personal.message, isNot(contains('2,000.00')));

    final jumbe = MpesaSms.parse('UKJB430TS6 Confirmed. Amount: Ksh1,250.50. Paid to: SHOP TILL: 123456 From: JOHN DOE '
        '0712***678 Date: 19/11/26 at 6:27 PM. MPESA Jumbe!')!;
    expect(jumbe.kind, 'jumbe');
    expect(jumbe.amountCents, 125050);
    expect(jumbe.payerName, 'JOHN DOE');

    final equity = MpesaSms.parse('Confirmed. KES. 1.00 from Jane Wanjiku received Ref. UKK3R41OJA on 20-11-2026 at 00:49. Thank you')!;
    expect(equity.kind, 'bank');
    expect(equity.code, 'UKK3R41OJA');
    expect(equity.amountCents, 100);

    expect(MpesaSms.parse('SJK1ABC2DE Confirmed. Ksh500.00 sent to JANE DOE 0712345678 on 17/11/26 at 12:47 PM.'), isNull);
    expect(MpesaSms.parse('UFAL477KQJ Confirmed. You sent: Ksh2,000.00. Received by: Petrol Station Till. TILL: 5678900. '
        'Your JumbeID: NK_74.'), isNull);
    expect(MpesaSms.fromPerson('+254 712 345 678'), isTrue);
    expect(MpesaSms.fromPerson('MPESA'), isFalse);
  });
}

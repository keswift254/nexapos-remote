import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/printing/thermal_receipt_builder.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/sale_item.dart';
import 'package:nexapos_mobile/features/checkout/receipt_screen.dart';

/// Can't verify a real thermal printer's physical output without hardware,
/// but the ESC/POS byte stream itself is fully checkable: the plain-text
/// portions (business name, item names, totals) are ASCII-range bytes
/// sitting alongside the binary command bytes, so decoding loosely as
/// Latin-1 and checking for the expected substrings catches the class of
/// bug that matters here - a wrong field reference, a paper-size crash,
/// a value silently dropped - without needing a byte-for-byte ESC/POS
/// protocol decoder.
void main() {
  // CapabilityProfile.load() reads a bundled JSON asset via Flutter's
  // AssetBundle, which needs the test binding initialized - automatic in
  // the real app via runApp(), not automatic in a plain `flutter test`.
  TestWidgetsFlutterBinding.ensureInitialized();

  ReceiptData buildData({required int paperWidthMm}) {
    final settings = BusinessSettings(
      businessName: 'Nax General Store',
      address: '123 Market Street',
      phone: '0700000000',
      receiptFooter: 'Thank you for shopping with us',
      currency: 'KES',
      paperWidthMm: paperWidthMm,
    );
    final sale = Sale(
      id: 'sale-1',
      saleNumber: 'RCPT-0001',
      userId: 'user-1',
      customerName: '',
      saleType: 'retail',
      paymentMethod: 'cash',
      subtotal: const Money(50000),
      discount: const Money(0),
      total: const Money(50000),
      status: 'paid',
      createdAt: DateTime(2026, 8, 23, 10, 30),
    );
    final items = [
      const SaleItem(
        id: 'item-1',
        saleId: 'sale-1',
        itemName: 'Photocopy A4',
        quantity: 2,
        unitPrice: Money(25000),
        costPrice: Money(10000),
        lineTotal: Money(50000),
      ),
    ];
    return ReceiptData(
      sale: sale,
      items: items,
      settings: settings,
      cashierName: 'Felix',
    );
  }

  group('buildThermalReceipt', () {
    test('compact (owner, 2026-12-10): subtotal, sale type and status only when they say something', () async {
      final plain = buildData(paperWidthMm: 58);
      final decoded = latin1.decode(await buildThermalReceipt(plain), allowInvalid: true);
      for (final gone in ['Subtotal', 'Discount', 'Sale type:', 'Status:', 'Date:', 'Cashier:']) {
        expect(decoded, isNot(contains(gone)), reason: gone);
      }
      expect(decoded, contains('23 Aug 2026 10:30'));
      expect(decoded, isNot(contains('| Felix')), reason: 'the name moved to Served by (2.1.8)');
      expect(decoded, contains('Served by: Felix'));

      final other = ReceiptData(
        sale: plain.sale.copyWith(
            saleType: 'wholesale', discount: const Money(5000), total: const Money(45000), status: 'pending'),
        items: plain.items,
        settings: plain.settings,
        cashierName: 'Felix',
      );
      final shown = latin1.decode(await buildThermalReceipt(other), allowInvalid: true);
      for (final kept in ['Subtotal', 'Discount', 'KES 50.00', 'Sale type: Wholesale', 'Status: PENDING']) {
        expect(shown, contains(kept), reason: kept);
      }
    });

    for (final width in [58, 80]) {
      test(
        'produces a ticket containing the sale\'s real content at ${width}mm',
        () async {
          final bytes = await buildThermalReceipt(
            buildData(paperWidthMm: width),
          );
          final decoded = latin1.decode(bytes, allowInvalid: true);

          expect(decoded, contains('NAX GENERAL STORE'));
          expect(decoded, contains('Powered by NEXAPOS'));
          expect(decoded, contains('123 Market Street'));
          expect(decoded, contains('RCPT-0001'));
          expect(decoded, contains('Felix'));
          expect(decoded, contains('Photocopy'));
          expect(decoded, contains('A4'));
          expect(decoded, contains('Paid: Cash'));
          expect(decoded, contains('Thank you for shopping with us'));
          expect(decoded, contains('For installation send WhatsApp: 0768415017'));
          expect(
            bytes.where((value) => value == 0x1d).length,
            greaterThanOrEqualTo(4),
          );
        },
      );
    }

    test('2.1.5: the P.O. Box, Tel, email and payment details; 2.1.8: Powered by straight under the WhatsApp line',
        () async {
      final data = buildData(paperWidthMm: 58);
      final bytes = await buildThermalReceipt(ReceiptData(
        sale: data.sale,
        items: data.items,
        settings: data.settings.copyWith(
          poBox: '123-00100 Nairobi',
          email: 'shop@example.com',
          receiptPaymentType: 'paybill',
          receiptPaymentNumber: '522522',
          receiptPaymentAccount: '1234567',
        ),
        cashierName: data.cashierName,
      ));
      final decoded = latin1.decode(bytes, allowInvalid: true);

      // 2.1.8 (owner, 2026-12-11): back to the normal font A - ESC M 0 - and never font B (ESC M 1)
      bool hasFontCommand(int n) {
        for (var i = 0; i + 2 < bytes.length; i++) {
          if (bytes[i] == 0x1b && bytes[i + 1] == 0x4d && bytes[i + 2] == n) return true;
        }
        return false;
      }
      expect(hasFontCommand(0), isTrue, reason: 'font A is chosen on every receipt (a printer keeps an older receipt\'s font B)');
      expect(hasFontCommand(1), isFalse, reason: 'no font B');
      expect(decoded, contains('P.O. Box 123-00100 Nairobi'));
      expect(decoded, contains('Tel: 0700000000'));
      expect(decoded, contains('Email: shop@example.com'));
      expect(decoded, contains('Paybill: 522522  Acc: 1234567'));
      final poweredBy = decoded.indexOf('Powered by NEXAPOS');
      final whatsApp = decoded.indexOf('For installation send WhatsApp');
      expect(poweredBy, greaterThan(whatsApp), reason: 'under the WhatsApp line');
      expect(decoded.substring(whatsApp, poweredBy), isNot(contains('Thank you')),
          reason: 'the shop\'s own footer comes after it, not in between (2.1.8, owner 2026-12-11)');
      expect(poweredBy, lessThan(decoded.lastIndexOf('\x1dv0')), reason: 'above the barcode now (GS v 0 = the barcode image)');
      expect(decoded.indexOf('Powered by NEXAPOS'), decoded.lastIndexOf('Powered by NEXAPOS'), reason: 'once');
    });

    test('omits optional fields entirely when they are blank, rather than printing empty lines', () async {
      final data = buildData(paperWidthMm: 58);
      final noExtras = ReceiptData(
        sale: data.sale,
        items: data.items,
        settings: data.settings.copyWith(
          address: '',
          phone: '',
          receiptFooter: '',
        ),
        cashierName: data.cashierName,
      );
      final bytes = await buildThermalReceipt(noExtras);
      final decoded = latin1.decode(bytes, allowInvalid: true);

      expect(decoded, isNot(contains('123 Market Street')));
      expect(decoded, contains('Thank you for shopping with us!'));
      expect(decoded, isNot(contains('Thank you for shopping with us\n')));
    });

    test('an M-Pesa (Manual) sale - paid to the shop\'s till or paybill - prints the customer\'s M-Pesa code as Reference', () async {
      final data = buildData(paperWidthMm: 58);
      final till = ReceiptData(
        sale: data.sale.copyWith(paymentMethod: 'mpesa_manual'),
        items: data.items,
        settings: data.settings,
        cashierName: data.cashierName,
        mpesaReference: 'UKH3R3NLTU',
      );
      final decoded = latin1.decode(await buildThermalReceipt(till), allowInvalid: true);
      expect(decoded, contains('Paid: M-Pesa | UKH3R3NLTU'), reason: 'method and code on one line (2.1.6)');
      expect(decoded, isNot(contains('(Manual)')));
      final cash = latin1.decode(await buildThermalReceipt(data), allowInvalid: true);
      expect(cash, isNot(contains('Reference:')), reason: 'no reference line on other sales');
    });
  });

  group('2.1.8 receipt (owner, 2026-12-11)', () {
    ReceiptData chemist({required int paperWidthMm, required List<SaleItem> items}) {
      final base = buildData(paperWidthMm: paperWidthMm);
      final total = Money(items.fold(0, (sum, i) => sum + i.lineTotal.cents));
      return ReceiptData(
        sale: base.sale.copyWith(subtotal: total, total: total),
        items: items,
        settings: base.settings.copyWith(chemistFeatures: true),
        cashierName: 'Wilson',
      );
    }

    SaleItem line(String name, int quantity, int priceCents) => SaleItem(
          id: 'i-$name',
          saleId: 'sale-1',
          itemName: name,
          quantity: quantity,
          unitPrice: Money(priceCents),
          costPrice: const Money(0),
          lineTotal: Money(priceCents * quantity),
        );

    test('Name / Qty / Price / Amount over the items, numbers lined up, on 58 mm and 80 mm', () async {
      for (final (width, chars) in [(58, 32), (80, 48)]) {
        final data = chemist(paperWidthMm: width, items: [
          line('cephlexin', 20, 1000),
          line('Ulgicid Susp 200ml (Pineapple Flavour)', 1, 39000),
          line('Big Order', 100, 125000),
        ]);
        final table = data.itemTable(chars);
        final all = [...table.header, ...table.lines];
        for (final l in all) {
          expect(l.length, lessThanOrEqualTo(chars), reason: '"$l" fits a $width mm line');
        }
        expect(table.header.join(' '), allOf(contains('Name'), contains('Qty'), contains('Price'), contains('Amount')));
        // cephlexin: beside its numbers on 80 mm; on 58 mm the 125,000.00 order leaves its column too narrow, so it
        // gets its own line with the numbers under it - never cut
        expect(table.lines.first, width == 80 ? startsWith('cephlexin ') : equals('cephlexin'));
        final numbers = table.lines.firstWhere((l) => l.endsWith(' 200.00'));
        expect(numbers, contains(' 20 '));
        expect(numbers, contains(' 10.00 '));
        // the long name: whole words, nothing cut, its numbers on the line after it
        final words = table.lines.join(' ').split(RegExp(r'\s+'));
        for (final w in ['Ulgicid', 'Susp', '200ml', '(Pineapple', 'Flavour)']) {
          expect(words, contains(w));
        }
        expect(table.lines.any((l) => l.endsWith('125,000.00')), isTrue);
        // every amount ends at the right edge, the same column as the Amount label
        expect(table.header.last.length, chars);
        for (final l in table.lines.where((l) => l.endsWith('.00'))) {
          expect(l.length, chars);
        }
        final decoded = latin1.decode(await buildThermalReceipt(data), allowInvalid: true);
        for (final l in all) {
          expect(decoded, contains(l));
        }
      }
    });

    test('a very narrow line puts each name on its own line with the numbers under it', () {
      final data = chemist(paperWidthMm: 58, items: [line('Panadol Extra', 1000, 9900)]);
      final table = data.itemTable(24);
      expect(table.header, ['Name', '   Qty Price    Amount'.padLeft(24)]);
      expect(table.lines.first, 'Panadol Extra');
      expect(table.lines[1], endsWith('99,000.00'));
      expect(table.lines[1].trim(), startsWith('1000'));
      for (final l in [...table.header, ...table.lines]) {
        expect(l.length, lessThanOrEqualTo(24));
      }
    });

    test('Served by under the payment, and the closing line follows the tick box', () async {
      final data = chemist(paperWidthMm: 58, items: [line('cephlexin', 20, 1000)]);
      final thanks = latin1.decode(await buildThermalReceipt(data), allowInvalid: true);
      expect(thanks, contains('Thank you for shopping with us!'));
      expect(thanks.indexOf('Served by: Wilson'), greaterThan(thanks.indexOf('Paid: Cash')));
      final recovery =
          latin1.decode(await buildThermalReceipt(data.withQuickRecovery(true)), allowInvalid: true);
      expect(recovery, contains('We wish you a quick recovery!'));
      expect(recovery, isNot(contains('Thank you for shopping with us!')));
    });

    test('amount lines are never broken: TOTAL double size when it fits half a line, else just tall', () async {
      for (final (width, chars) in [(58, 32), (80, 48)]) {
        for (final cents in [50000, 12500000, 123456700]) {
          final data = chemist(paperWidthMm: width, items: [line('Big', 1, cents)]);
          final cash = ReceiptData(
            sale: data.sale.copyWith(cashReceived: Money(cents + 100000)),
            items: data.items,
            settings: data.settings,
            cashierName: data.cashierName,
          );
          final bytes = await buildThermalReceipt(cash);
          final decoded = latin1.decode(bytes, allowInvalid: true);
          final total = cash.sale.total.format(currency: 'KES');
          final totalLine = RegExp('TOTAL +${RegExp.escape(total)}\n');
          expect(decoded, matches(totalLine), reason: '$width mm, $total on one line');
          final printed = totalLine.firstMatch(decoded)!.group(0)!.trimRight();
          final doubleWidth = printed.length <= chars ~/ 2;
          expect(printed.length, doubleWidth ? chars ~/ 2 : chars, reason: 'right edge');
          // GS ! n just before TOTAL: 0x11 = double width and height, 0x01 = double height only
          final style = decoded.codeUnitAt(decoded.lastIndexOf('\x1d!', decoded.indexOf('TOTAL')) + 2);
          expect(style, doubleWidth ? 0x11 : 0x01, reason: '$width mm $total');
          final received = cash.sale.cashReceived!.format(currency: 'KES');
          expect(decoded, matches(RegExp('Cash received +${RegExp.escape(received)}\n')));
        }
      }
    });

    test('wrapReceiptText breaks between words, and cuts a word longer than a line', () {
      expect(wrapReceiptText('Ulgicid Susp 200ml', 8), ['Ulgicid', 'Susp', '200ml']);
      expect(wrapReceiptText('Amoxicillin', 5), ['Amoxi', 'cilli', 'n']);
      expect(wrapReceiptText('', 5), ['']);
    });
  });

  group('buildTestTicket', () {
    for (final width in [58, 80]) {
      test(
        'produces a readable test page at ${width}mm without needing a real sale',
        () async {
          final bytes = await buildTestTicket(width);
          final decoded = latin1.decode(bytes, allowInvalid: true);

          expect(decoded, contains('NexaPOS'));
          expect(decoded, contains('Test print'));
        },
      );
    }
  });
}

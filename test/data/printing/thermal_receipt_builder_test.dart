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
      expect(decoded, contains('23 Aug 2026 10:30 | Felix'));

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
          expect(decoded, contains('Photocopy A4'));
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

    test('2.1.5: the small font, the P.O. Box, Tel, email and payment details, and Powered by at the very bottom',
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

      expect(decoded, contains('M'), reason: 'the printer is switched to its smaller font B');
      expect(decoded, contains('P.O. Box 123-00100 Nairobi'));
      expect(decoded, contains('Tel: 0700000000'));
      expect(decoded, contains('Email: shop@example.com'));
      expect(decoded, contains('Paybill: 522522  Acc: 1234567'));
      final poweredBy = decoded.indexOf('Powered by NEXAPOS');
      expect(poweredBy, greaterThan(decoded.indexOf('For installation send WhatsApp')), reason: 'at the bottom, not the top');
      expect(poweredBy, greaterThan(decoded.lastIndexOf('v0')), reason: 'after the barcode');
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

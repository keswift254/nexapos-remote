import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/printing/thermal_receipt_builder.dart';
import 'package:nexapos_mobile/data/printing/receipt_raster.dart';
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

  /// What the receipt prints, its wrapped lines joined back into one text - what a reader sees (2.1.11: the receipt
  /// is drawn as pictures, so the printer's bytes no longer hold the words).
  String flatText(ReceiptData data) => receiptPrintText(data).replaceAll('\n', ' ');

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
      final decoded = flatText(plain);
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
      final shown = flatText(other);
      for (final kept in ['Subtotal', 'Discount', 'KES 50', 'Sale type: Wholesale', 'Status: PENDING']) {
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
          final decoded = flatText(buildData(paperWidthMm: width));

          expect(decoded, contains('NAX GENERAL STORE'));
          expect(decoded, contains('Powered by NEXAPOS'));
          expect(decoded, contains('123 Market Street'));
          expect(decoded, contains('Receipt #: T0001'), reason: 'the last 5 letters / numbers of RCPT-0001 (2.1.11)');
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
      final receipt = ReceiptData(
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
      );
      final bytes = await buildThermalReceipt(receipt);
      final decoded = flatText(receipt);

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
      expect(decoded, matches(RegExp('Paybill: 522522 +Acc: 1234567')));
      final poweredBy = decoded.indexOf('Powered by NEXAPOS');
      final whatsApp = decoded.indexOf('For installation send WhatsApp');
      expect(poweredBy, greaterThan(whatsApp), reason: 'under the WhatsApp line');
      expect(decoded.substring(whatsApp, poweredBy), isNot(contains('Thank you')),
          reason: 'the shop\'s own footer comes after it, not in between (2.1.8, owner 2026-12-11)');
      expect(decoded.trimRight(), endsWith('Thank you for shopping with us'),
          reason: 'the shop footer is the last line - the barcode follows it');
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
      final decoded = flatText(noExtras);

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
      final decoded = flatText(till);
      expect(decoded, contains('Paid: M-Pesa | UKH3R3NLTU'), reason: 'method and code on one line (2.1.6)');
      expect(decoded, isNot(contains('(Manual)')));
      final cash = flatText(data);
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
      // 2.1.11: 22 / 33 characters to a line on the picture receipt, 32 / 48 in the printer's own letters
      for (final (width, chars) in [(58, 22), (80, 33), (58, 32), (80, 48)]) {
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
        // cephlexin: beside its numbers when the line has room; with 22 characters the 125,000 order leaves its column
        // too narrow, so it gets its own line with the numbers under it - never cut
        expect(table.lines.first, chars == 22 ? equals('cephlexin') : startsWith('cephlexin '));
        // 2.1.11: no ".00" on whole amounts - 10, 200, 1,250, 125,000
        final numbers = table.lines.firstWhere((l) => l.endsWith(' 200'));
        expect(table.header, hasLength(1));
        expect(numbers, contains(' 20 '));
        expect(numbers, contains(' 10 '));
        expect(all.join(' '), isNot(contains('.00')));
        // the long name: whole words, nothing cut, its numbers on the line after it
        final words = table.lines.join(' ').split(RegExp(r'\s+'));
        for (final w in ['Ulgicid', 'Susp', '200ml', '(Pineapple', 'Flavour)']) {
          expect(words, contains(w));
        }
        expect(table.lines.any((l) => l.endsWith('125,000')), isTrue);
        // every amount ends at the right edge, the same column as the Amount label
        expect(table.header.last.length, chars);
        for (final l in table.lines.where((l) => data.itemRows.any((r) => l.endsWith(' ${r.amount}')))) {
          expect(l.length, chars);
        }
        final layout = chars == ReceiptPrintLayout.picture(width).chars
            ? ReceiptPrintLayout.picture(width)
            : ReceiptPrintLayout.text(width);
        final printed = receiptPrintLines(data, layout).map((l) => l.text).toList();
        for (final l in all) {
          expect(printed, contains(l), reason: '$width mm, $chars characters');
        }
      }
    });

    test('a very narrow line puts each name on its own line with the numbers under it', () {
      final data = chemist(paperWidthMm: 58, items: [line('Panadol Extra', 1000, 9900)]);
      final table = data.itemTable(18);
      expect(table.header, ['Name', '  Qty Price Amount']);
      expect(table.lines.first, 'Panadol Extra');
      expect(table.lines[1], endsWith('99,000'));
      expect(table.lines[1].trim(), startsWith('1000'));
      for (final l in [...table.header, ...table.lines]) {
        expect(l.length, lessThanOrEqualTo(18));
      }
    });

    test('Served by under the payment, and the closing line follows the tick box', () async {
      final data = chemist(paperWidthMm: 58, items: [line('cephlexin', 20, 1000)]);
      final thanks = flatText(data);
      expect(thanks, contains('Thank you for shopping with us!'));
      expect(thanks.indexOf('Served by: Wilson'), greaterThan(thanks.indexOf('Paid: Cash')));
      final recovery =
          flatText(data.withQuickRecovery(true));
      expect(recovery, contains('We wish you a quick recovery!'));
      expect(recovery, isNot(contains('Thank you for shopping with us!')));
    });

    test('amount lines are never broken: TOTAL big when it fits its line, else ordinary size', () async {
      for (final width in [58, 80]) {
        for (final layout in [ReceiptPrintLayout.picture(width), ReceiptPrintLayout.text(width)]) {
          for (final cents in [50000, 12500000, 123456700]) {
            final data = chemist(paperWidthMm: width, items: [line('Big', 1, cents)]);
            final cash = ReceiptData(
              sale: data.sale.copyWith(cashReceived: Money(cents + 100000)),
              items: data.items,
              settings: data.settings,
              cashierName: data.cashierName,
            );
            final lines = receiptPrintLines(cash, layout);
            final total = cash.sale.total.formatForReceipt(currency: 'KES');
            final reason = '$width mm, ${layout.chars} characters, $total';
            final totalLine = lines.firstWhere((l) => l.text.startsWith('TOTAL'));
            final big = 'TOTAL $total'.length <= layout.totalChars;
            // a picture receipt draws a longer TOTAL as big as its line allows - still bigger than the other lines
            final shrunk = !big && layout.canShrink && 'TOTAL $total'.length <= layout.chars;
            expect(totalLine.style, big || shrunk ? ReceiptLineStyle.total : ReceiptLineStyle.heading, reason: reason);
            expect(totalLine.shrunk, shrunk, reason: reason);
            expect(totalLine.text, matches(RegExp('^TOTAL +${RegExp.escape(total)}\$')), reason: reason);
            expect(
              totalLine.text.length,
              big ? layout.totalChars : (shrunk ? 'TOTAL $total'.length : layout.chars),
              reason: '$reason: right edge',
            );
            if (shrunk) {
              expect(await drawReceiptLines([totalLine], layout), hasLength(1), reason: '$reason: fits one line');
            }
            // Cash received: on one line when it fits, else the amount on its own line under the label - never cut
            final received = cash.sale.cashReceived!.formatForReceipt(currency: 'KES');
            final at = lines.indexWhere((l) => l.text.startsWith('Cash received'));
            if ('Cash received $received'.length <= layout.chars) {
              expect(lines[at].text, matches(RegExp('^Cash received +${RegExp.escape(received)}\$')), reason: reason);
            } else {
              expect(lines[at].text, 'Cash received', reason: reason);
              expect(lines[at + 1].text, received.padLeft(layout.chars), reason: reason);
            }
            for (final l in lines.where((l) => !l.shrunk)) {
              final max = switch (l.style) {
                ReceiptLineStyle.title => layout.titleChars,
                ReceiptLineStyle.total => layout.totalChars,
                _ => layout.chars,
              };
              expect(l.text.length, lessThanOrEqualTo(max), reason: '$reason: "${l.text}" fits its line');
            }
          }
        }
      }
    });

    test('numbers too wide to sit side by side: the name, then "quantity x price" and the amount (2.1.11)', () {
      final data = chemist(paperWidthMm: 58, items: [line('Big Order', 1000, 1250050), line('Pen', 2, 5000)]);
      final table = data.itemTable(22);
      expect(table.header, ['Name', 'Qty x Price     Amount']);
      expect(table.lines, [
        'Big Order',
        '1000 x 12,500.50',
        '12,500,500'.padLeft(22),
        'Pen',
        '2 x 50${'100'.padLeft(16)}',
      ]);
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

  group('2.1.11 receipt: big, sharp writing drawn as pictures (owner, 2026-12-13)', () {
    ReceiptData fullReceipt(int paperWidthMm) {
      final base = buildData(paperWidthMm: paperWidthMm);
      return ReceiptData(
        sale: base.sale.copyWith(cashReceived: const Money(100000), saleNumber: 'E71CE7-20261211093149-TJ4W'),
        items: base.items,
        settings: base.settings.copyWith(
          chemistFeatures: true,
          poBox: '100 Town',
          receiptPaymentType: 'buy_goods',
          receiptPaymentNumber: '123456',
        ),
        cashierName: 'Wilson',
      ).withQuickRecovery(true);
    }

    /// The GS v 0 pictures in [bytes], in order: their width in bytes (8 dots each) and height in dots.
    List<({int widthBytes, int height})> pictures(List<int> bytes) {
      final found = <({int widthBytes, int height})>[];
      for (var i = 0; i + 7 < bytes.length; i++) {
        if (bytes[i] == 0x1d && bytes[i + 1] == 0x76 && bytes[i + 2] == 0x30) {
          final widthBytes = bytes[i + 4] + 256 * bytes[i + 5];
          final height = bytes[i + 6] + 256 * bytes[i + 7];
          found.add((widthBytes: widthBytes, height: height));
          i += 7 + widthBytes * height;
        }
      }
      return found;
    }

    test('the receipt fonts are Roboto Mono regular and bold, loaded from the app\'s own files', () async {
      await ensureReceiptFont();
      // 0.6 of the font size per character, regular and bold alike - the test font (Ahem) or a stand-in would not be
      // 0.6, or not monospaced
      expect(receiptFontAdvance(), closeTo(0.6, 0.01));
      // not everything bold (owner, 2026-12-13): only the shop name, the labels, the payment details and TOTAL
      expect(ReceiptLineStyle.values.where(receiptLineIsBold),
          unorderedEquals([ReceiptLineStyle.title, ReceiptLineStyle.total, ReceiptLineStyle.heading, ReceiptLineStyle.rule]));
      final lines = receiptPrintLines(fullReceipt(58), ReceiptPrintLayout.picture(58));
      for (final text in ['Paid: Cash', 'Served by: Wilson', 'Photocopy A4']) {
        expect(lines.firstWhere((l) => l.text.startsWith(text)).style, ReceiptLineStyle.normal, reason: text);
      }
    });

    test('the receipt number: at most 5 letters / numbers, the end of the full number; the barcode keeps it all', () {
      expect(shortReceiptNumber('E71CE7-20261211093149-TJ4W'), '9TJ4W');
      expect(shortReceiptNumber('RCPT-0001'), 'T0001');
      expect(shortReceiptNumber('R-1'), 'R-1');
      expect(shortReceiptNumber('AB12'), 'AB12');
      expect(shortReceiptNumber('SALE-1'), 'SALE1');
      final data = fullReceipt(58);
      expect(receiptPrintText(data), contains('Receipt #: 9TJ4W'));
      expect(receiptPrintText(data), isNot(contains('E71CE7')));
    });

    test('whole amounts have no ".00"; amounts with cents keep them', () {
      expect(const Money(1339000).formatForReceipt(currency: 'KES'), 'KES 13,390');
      expect(const Money(1250).formatForReceipt(currency: 'KES'), 'KES 12.50');
      expect(const Money(-20000).formatForReceipt(currency: 'KES'), '-KES 200');
      expect(const Money(0).formatForReceipt(currency: 'KES'), 'KES 0');
      expect(const Money(1339000).format(currency: 'KES'), 'KES 13,390.00', reason: 'everywhere else unchanged');
      final text = receiptPrintText(fullReceipt(80));
      expect(text, contains('TOTAL'));
      expect(text, isNot(contains('.00')));
    });

    test('every line is a paper-wide picture, then the barcode; no double-height printer letters any more', () async {
      for (final (width, dots) in [(58, 384), (80, 576)]) {
        final data = fullReceipt(width);
        final bytes = await buildThermalReceipt(data);
        final lines = receiptPrintLines(data, ReceiptPrintLayout.picture(width));
        final drawn = pictures(bytes);
        expect(drawn.length, lines.length + 1, reason: '$width mm: one picture per line, then the barcode');
        for (final p in drawn.take(lines.length)) {
          expect(p.widthBytes * 8, dots, reason: '$width mm: across the paper');
          expect(p.height, inInclusiveRange(12, 80), reason: '$width mm: one line high');
        }
        expect(drawn.last, (widthBytes: 48, height: 72), reason: 'the barcode, as before');
        // no GS ! (character size) at all: the printer's letters are not enlarged
        for (var i = 0; i + 1 < bytes.length; i++) {
          if (bytes[i] == 0x1d && bytes[i + 1] == 0x76) {
            i += 7 + (bytes[i + 4] + 256 * bytes[i + 5]) * (bytes[i + 6] + 256 * bytes[i + 7]);
            continue;
          }
          expect(bytes[i] == 0x1d && bytes[i + 1] == 0x21, isFalse, reason: '$width mm: GS ! at $i');
        }
      }
    });

    test('letters about one and a half times the printer\'s own, at their natural shape - not stretched', () async {
      for (final width in [58, 80]) {
        final layout = ReceiptPrintLayout.picture(width);
        final drawn = await drawReceiptLines([const ReceiptPrintLine('HHHH')], layout);
        final image = drawn.single;
        expect(image.width, layout.paperDots);
        var top = image.height, bottom = -1, left = image.width, right = -1;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            if (image.getPixel(x, y).luminance < 128) {
              top = y < top ? y : top;
              bottom = y > bottom ? y : bottom;
              left = x < left ? x : left;
              right = x > right ? x : right;
            }
          }
        }
        final capHeight = bottom - top + 1;
        final charWidth = layout.paperDots / layout.chars;
        // the printer's font A: 12 dots a character, capitals about 17 dots high; 2.1.10 doubled that to 34 at the
        // same 12 dots wide (stretched). Now about 24 dots high, 17.5 dots a character.
        expect(capHeight, inInclusiveRange(22, 27), reason: '$width mm');
        expect(capHeight / charWidth, lessThan(1.6), reason: '$width mm: natural proportions (2.1.10: 2.8)');
        expect((right - left + 1) / 4, lessThan(charWidth), reason: '$width mm: four letters fit four characters');
      }
    });

    test('a shop name a little too long is drawn smaller to fit, never cut; a line too long is refused', () async {
      for (final width in [58, 80]) {
        final layout = ReceiptPrintLayout.picture(width);
        final data = fullReceipt(width);
        final lines = receiptPrintLines(data, layout);
        final drawn = await drawReceiptLines(lines, layout);
        expect(drawn.length, lines.length);
        final long = ReceiptData(
          sale: data.sale,
          items: data.items,
          settings: data.settings.copyWith(businessName: 'Sample Pharmacy'),
          cashierName: 'Wilson',
        );
        final title = receiptPrintLines(long, layout).first;
        expect(title.text, 'SAMPLE PHARMACY', reason: '$width mm: on one line');
        expect(title.style, ReceiptLineStyle.title);
      }
      await expectLater(
        drawReceiptLines([ReceiptPrintLine('x' * 40)], ReceiptPrintLayout.picture(58)),
        throwsStateError,
        reason: 'a line that does not fit would break the columns - the receipt then prints in the printer\'s letters',
      );
    });

    test('Name / Qty / Price / Amount sit above the dashed line, the items under it', () {
      for (final width in [58, 80]) {
        for (final layout in [ReceiptPrintLayout.picture(width), ReceiptPrintLayout.text(width)]) {
          final lines = receiptPrintLines(fullReceipt(width), layout);
          final texts = lines.map((l) => l.text).toList();
          final date = texts.indexWhere((l) => l.contains('23 Aug 2026'));
          final header = texts.indexWhere((l) => l.startsWith('Name'));
          final item = texts.indexWhere((l) => l.startsWith('Photocopy'));
          final reason = '$width mm, ${layout.chars} characters';
          expect(header, date + 1, reason: '$reason: the labels straight under the date');
          expect(texts.sublist(header, item).join(' '), allOf(contains('Qty'), contains('Price'), contains('Amount')));
          expect(lines[item - 1].style, ReceiptLineStyle.rule, reason: '$reason: the dashed line under the labels');
          expect(lines[header].style, ReceiptLineStyle.heading, reason: 'labels bold in the printer\'s letters');
          expect(lines[item].style, ReceiptLineStyle.normal);
        }
      }
    });

    test('if the pictures can\'t be drawn, the receipt prints in the printer\'s own letters at normal size', () async {
      final data = fullReceipt(58);
      final bytes = await buildThermalReceipt(data, asPictures: false);
      final decoded = latin1.decode(bytes, allowInvalid: true);
      for (final l in receiptPrintLines(data, ReceiptPrintLayout.text(58)).where((l) => l.style != ReceiptLineStyle.rule)) {
        expect(decoded, contains(l.text));
      }
      expect(pictures(bytes).length, 1, reason: 'only the barcode');
      // GS ! sizes used: normal (0x00) and the double-size shop name / TOTAL (0x11) - no double height alone (0x01)
      final sizes = <int>{};
      for (var i = 0; i + 2 < bytes.length; i++) {
        if (bytes[i] == 0x1d && bytes[i + 1] == 0x76) break;
        if (bytes[i] == 0x1d && bytes[i + 1] == 0x21) sizes.add(bytes[i + 2]);
      }
      expect(sizes, everyElement(isIn([0x00, 0x11])));
    });
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/printing/thermal_printer_service.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/sale_item.dart';
import 'package:nexapos_mobile/features/checkout/receipt_screen.dart';

/// Owner, 2026-12-11: with Chemist features on, a receipt ends "We wish you a quick recovery!" - a tick box on the
/// receipt screen switches it back to "Thank you for shopping with us!" - and says who served, under Name / Qty / Price
/// / Amount labelled items.
class _Printer extends ThermalPrinterService {
  _Printer() : super(const FlutterSecureStorage());
  final printed = <ReceiptData>[];
  @override
  Future<void> printReceipt(ReceiptData data) async => printed.add(data);
}

ReceiptData _data({required bool chemist}) => ReceiptData(
      sale: Sale(
        id: 'sale-1',
        saleNumber: 'R-1',
        userId: 'user-1',
        customerName: '',
        saleType: 'retail',
        paymentMethod: 'cash',
        subtotal: const Money(20000),
        discount: const Money.zero(),
        total: const Money(20000),
        status: 'paid',
        createdAt: DateTime(2026, 12, 10, 17, 13),
      ),
      items: const [
        SaleItem(
          id: 'i-1',
          saleId: 'sale-1',
          itemName: 'cephlexin',
          quantity: 20,
          unitPrice: Money(1000),
          costPrice: Money(500),
          lineTotal: Money(20000),
        ),
      ],
      settings: BusinessSettings(businessName: 'Tembo Pharmacy', currency: 'KES', paperWidthMm: 58, chemistFeatures: chemist),
      cashierName: 'wilson',
    );

void main() {
  Future<_Printer> pump(WidgetTester tester, {required bool chemist}) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final printer = _Printer();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        receiptDataProvider('sale-1').overrideWith((ref) async => _data(chemist: chemist)),
        thermalPrinterServiceProvider.overrideWithValue(printer),
      ],
      child: const MaterialApp(home: ReceiptScreen(saleId: 'sale-1')),
    ));
    await tester.pumpAndSettle();
    return printer;
  }

  String closing(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('receipt-closing'))).data!;

  testWidgets('Chemist features on: ticked by default, prints the quick-recovery wish; unticked, the thank-you',
      (tester) async {
    final printer = await pump(tester, chemist: true);
    final box = find.byKey(const Key('receipt-quick-recovery'));
    expect(box, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(box).value, isTrue);
    expect(closing(tester), 'We wish you a quick recovery!');

    await tester.tap(find.text('Print to thermal printer'));
    await tester.pumpAndSettle();
    expect(printer.printed.single.closingLine, 'We wish you a quick recovery!');

    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);
    expect(closing(tester), 'Thank you for shopping with us!');
    await tester.tap(find.text('Print to thermal printer'));
    await tester.pumpAndSettle();
    expect(printer.printed.last.closingLine, 'Thank you for shopping with us!');
  });

  testWidgets('Chemist features off: no tick box, the thank-you as always', (tester) async {
    final printer = await pump(tester, chemist: false);
    expect(find.byKey(const Key('receipt-quick-recovery')), findsNothing);
    expect(closing(tester), 'Thank you for shopping with us!');
    await tester.tap(find.text('Print to thermal printer'));
    await tester.pumpAndSettle();
    expect(printer.printed.single.closingLine, 'Thank you for shopping with us!');
  });

  testWidgets('Served by under the payment, the date on its own, labelled item columns, Powered by under WhatsApp',
      (tester) async {
    await pump(tester, chemist: true);
    expect(find.byKey(const Key('receipt-date')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('receipt-date'))).data, '10 Dec 2026 17:13');
    expect(find.text('Served by: wilson'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Served by: wilson')).dy,
        greaterThan(tester.getTopLeft(find.byKey(const Key('receipt-payment'))).dy));
    final items = find.byKey(const Key('receipt-items'));
    for (final label in ['Name', 'Qty', 'Price', 'Amount', 'cephlexin', '20', '10.00', '200.00']) {
      expect(find.descendant(of: items, matching: find.text(label)), findsOneWidget, reason: label);
    }
    // the labels above the line, the items under it (2.1.10, owner 2026-12-11)
    final labelsBottom = tester.getBottomLeft(find.descendant(of: items, matching: find.text('Name'))).dy;
    final line = tester.getTopLeft(find.descendant(of: items, matching: find.byType(Divider)).first).dy;
    final firstItem = tester.getTopLeft(find.descendant(of: items, matching: find.text('cephlexin'))).dy;
    expect(line, greaterThanOrEqualTo(labelsBottom));
    expect(line, lessThan(firstItem));
    final whatsApp = tester.getBottomLeft(find.textContaining('For installation send WhatsApp')).dy;
    final poweredBy = tester.getTopLeft(find.byKey(const Key('receipt-powered-by'))).dy;
    expect(poweredBy, greaterThanOrEqualTo(whatsApp));
    expect(poweredBy - whatsApp, lessThan(4), reason: 'straight under it');
  });
}

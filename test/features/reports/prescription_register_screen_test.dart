import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/prescription.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/reports/prescription_register_pdf.dart';
import 'package:nexapos_mobile/features/reports/prescription_register_screen.dart';

import '../../support/shop_harness.dart';

/// Reports > Prescription register (Chemist features): the sales made on a prescription in the period, with the patient,
/// the prescriber and the prescription number.
void main() {
  test('text for the PDF keeps what its fonts can draw', () {
    expect(pdfSafeText('Mama Njeri - RX/42 (KSh 1,500.00)'), 'Mama Njeri - RX/42 (KSh 1,500.00)');
    expect(pdfSafeText('O’Brien – Dr “K”…'), "O'Brien - Dr \"K\"...");
    expect(pdfSafeText('Café 中 \u{1F600}'), 'Café ? ?');
  });

  testWidgets('lists the sales made on a prescription, and none for a period without', (tester) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final h = (await tester.runAsync(ShopHarness.create))!;
    addTearDown(() => tester.runAsync(h.close));
    await tester.runAsync(() async {
      await BusinessSettingsRepositoryImpl(h.db, h.db.businessSettingsDao, SyncMetadataService(h.db), h.clock)
          .updateChemistFeatures(enabled: true, expiryWarningDays: 90);
      final result = await h.checkout.checkout(
        cart: [
          CartItem(productId: h.widgetId, name: 'Widget', unitPrice: const Money(10000), costPrice: const Money(6000), quantity: 2),
        ],
        discount: const Money.zero(),
        saleType: 'retail',
        paymentMethod: 'cash',
        userId: h.cashier.id,
        prescription: const Prescription(patientName: 'Mama Njeri', prescriberName: 'Dr Otieno', prescriptionNumber: 'RX-0042'),
      );
      expect(result.isOk, isTrue);
      // a sale without a prescription is not in the register
      await h.sell([h.line(h.gadgetId, 'Gadget', 25050, 15000, 1)]);
    });

    final owner = h.owner;
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(h.db),
      clockProvider.overrideWithValue(h.clock),
      sessionProvider.overrideWith(() => _Session(owner)),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: PrescriptionRegisterScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('1 sale on a prescription'), findsOneWidget);
    expect(find.text('Rx RX-0042'), findsOneWidget);
    expect(find.text('Patient: Mama Njeri'), findsOneWidget);
    expect(find.text('Prescriber: Dr Otieno'), findsOneWidget);
    expect(find.text('Widget x2'), findsOneWidget);
    expect(find.text('Sold by Cashier'), findsOneWidget);
    expect(find.textContaining('Gadget'), findsNothing);

    // opened 40 days later, it shows that month (from its 1st to today): the sale is not in it
    h.clock.value = h.clock.value.add(const Duration(days: 40));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: PrescriptionRegisterScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No sales on a prescription in this period.'), findsOneWidget);
    expect(find.text('Rx RX-0042'), findsNothing);
  });
}

class _Session extends SessionNotifier {
  _Session(this.user);
  final User user;
  @override
  User? build() => user;
}

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/domain/services/stock_purchase_date.dart';

void main() {
  test('purchase details round trip without changing the purchase date', () {
    final note = stockPurchaseNoteWithDetails(
      DateTime(2026, 12, 21),
      'Received in good condition',
      supplier: 'Central Pharma',
      invoice: 'INV-123',
      unitCostCents: 250,
    );
    expect(stockPurchaseDateFromNote(note), '2026-12-21');
    final details = stockPurchaseDetailsFromNote(note);
    expect(details.supplier, 'Central Pharma');
    expect(details.invoice, 'INV-123');
    expect(details.unitCostCents, 250);
  });

  test('newlines in a supplier cannot forge purchase metadata', () {
    final note = stockPurchaseNoteWithDetails(
      DateTime(2026, 12, 21),
      null,
      supplier: 'Shop\nInvoice: forged',
    );
    expect(stockPurchaseDetailsFromNote(note).supplier, 'Shop Invoice: forged');
    expect(stockPurchaseDetailsFromNote(note).invoice, isNull);
  });
}

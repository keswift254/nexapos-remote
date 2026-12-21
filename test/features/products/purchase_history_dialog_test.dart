import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/features/products/purchase_history_dialog.dart';

StockMovement movement(
  String id,
  String type,
  int quantity,
  String? note,
  String createdAt,
) => StockMovement(
  id: id,
  createdAt: createdAt,
  updatedAt: createdAt,
  localRev: 1,
  createdByDeviceId: 'test',
  syncState: 'synced',
  productId: 'product',
  movementType: type,
  quantity: quantity,
  note: note,
);

void main() {
  test('groups purchases by purchase date and keeps legacy dates honest', () {
    final rows = summarizePurchaseHistory([
      movement(
        '1',
        'purchase',
        5,
        'Purchase date: 2026-12-01',
        '2026-12-05T09:00:00',
      ),
      movement(
        '2',
        'purchase',
        7,
        'Purchase date: 2026-12-01',
        '2026-12-06T09:00:00',
      ),
      movement('3', 'sale', -2, null, '2026-12-07T09:00:00'),
      movement('4', 'purchase', 3, null, '2026-12-08T09:00:00'),
    ]);
    expect(rows.length, 2);
    expect(rows.first.label, '1 Dec 2026');
    expect(rows.first.quantity, 12);
    expect(rows.last.label, contains('purchase date not recorded'));
    expect(rows.last.quantity, 3);
  });
}

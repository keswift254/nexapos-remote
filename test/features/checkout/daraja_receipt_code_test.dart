import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/features/checkout/receipt_screen.dart';

void main() {
  test('only a marked Safaricom code may appear on a gateway receipt', () {
    expect(darajaReceiptCode('daraja-receipt:TXY1234567'), 'TXY1234567');
    expect(darajaReceiptCode('SALE-1'), isNull);
    expect(darajaReceiptCode('daraja-receipt:'), isNull);
    expect(darajaReceiptCode(null), isNull);
  });
}

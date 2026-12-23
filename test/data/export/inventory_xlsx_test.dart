import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/export/inventory_xlsx.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';

void main() {
  test('Excel export includes all products, categories and numeric stock and prices', () {
    final products = [
      const Product(
        id: '1',
        sku: 'PCM-500',
        name: 'PCM tabs 500',
        categoryId: 'pain',
        barcode: '123456789',
        retailPrice: Money(12550),
        wholesalePrice: Money(10000),
        costPrice: Money(8000),
        stockQty: 42,
        reorderLevel: 5,
        status: 'active',
      ),
      const Product(
        id: '2',
        sku: 'OLD',
        name: 'Old stock',
        categoryId: 'pain',
        retailPrice: Money(100),
        wholesalePrice: Money.zero(),
        costPrice: Money.zero(),
        stockQty: 0,
        reorderLevel: 0,
        status: 'disabled',
      ),
    ];
    final bytes = buildInventoryXlsx(products, [
      const Category(
        id: 'pain',
        name: 'Painkillers',
        status: 'active',
        section: 'pharmacy',
      ),
    ]);
    final sheet = Excel.decodeBytes(bytes).tables.values.first;
    expect(sheet.rows.length, 3);
    expect(sheet.rows[1][0]?.value.toString(), 'PCM tabs 500');
    expect(sheet.rows[1][3]?.value.toString(), 'Painkillers');
    expect(sheet.rows[1][4]?.value.toString(), '42');
    expect(sheet.rows[1][6]?.value.toString(), '125.5');
    expect(sheet.rows[2][9]?.value.toString(), 'disabled');
    expect(
      Excel.decodeBytes(bytes)
          .tables['Purchase history']
          ?.rows
          .first
          .first
          ?.value
          .toString(),
      'Product',
    );
  });
}

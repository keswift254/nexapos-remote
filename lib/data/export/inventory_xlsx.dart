import 'dart:typed_data';

import 'package:excel/excel.dart';

import '../../domain/entities/category.dart';
import '../../domain/entities/product.dart';
import '../local/database.dart' show StockMovement;
import '../../domain/services/stock_purchase_date.dart';

/// A complete, read-only inventory snapshot for Excel and category review.
Uint8List buildInventoryXlsx(
  List<Product> products,
  List<Category> categories, {
  List<StockMovement> purchases = const [],
}) {
  final names = {for (final category in categories) category.id: category.name};
  final workbook = Excel.createExcel();
  final sheet = workbook[workbook.getDefaultSheet() ?? 'Sheet1'];
  sheet.appendRow([
    for (final title in [
      'Product name',
      'SKU',
      'Barcode',
      'Category',
      'Stock quantity',
      'Reorder level',
      'Retail price (KES)',
      'Wholesale price (KES)',
      'Cost price (KES)',
      'Status',
      'Prescription only',
    ])
      TextCellValue(title),
  ]);
  for (final product in products) {
    sheet.appendRow([
      TextCellValue(product.name),
      TextCellValue(product.sku),
      TextCellValue(product.barcode ?? ''),
      TextCellValue(names[product.categoryId] ?? ''),
      IntCellValue(product.stockQty),
      IntCellValue(product.reorderLevel),
      DoubleCellValue(product.retailPrice.toMajorDouble),
      DoubleCellValue(product.wholesalePrice.toMajorDouble),
      DoubleCellValue(product.costPrice.toMajorDouble),
      TextCellValue(product.status),
      TextCellValue(product.prescriptionOnly ? 'Yes' : 'No'),
    ]);
  }
  final productNames = {
    for (final product in products) product.id: product.name,
  };
  final history = workbook['Purchase history'];
  history.appendRow([
    for (final title in [
      'Product',
      'Purchase date',
      'Quantity',
      'Supplier',
      'Invoice',
      'Unit cost (KES)',
      'Total cost (KES)',
      'Recorded at',
    ])
      TextCellValue(title),
  ]);
  for (final purchase in purchases) {
    if (purchase.movementType != 'purchase' || purchase.quantity <= 0) continue;
    final details = stockPurchaseDetailsFromNote(purchase.note);
    history.appendRow([
      TextCellValue(productNames[purchase.productId] ?? purchase.productId),
      TextCellValue(stockPurchaseDateFromNote(purchase.note) ?? ''),
      IntCellValue(purchase.quantity),
      TextCellValue(details.supplier ?? ''),
      TextCellValue(details.invoice ?? ''),
      details.unitCostCents == null
          ? TextCellValue('')
          : DoubleCellValue(details.unitCostCents! / 100),
      details.unitCostCents == null
          ? TextCellValue('')
          : DoubleCellValue(details.unitCostCents! * purchase.quantity / 100),
      TextCellValue(purchase.createdAt),
    ]);
  }
  final bytes = workbook.encode();
  if (bytes == null) throw StateError('Could not create the Excel file.');
  return Uint8List.fromList(bytes);
}

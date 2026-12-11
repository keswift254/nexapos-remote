import 'dart:typed_data';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';

import '../../features/checkout/receipt_screen.dart' show ReceiptData;
import 'receipt_branding.dart';

/// Mirrors receipt_pdf.dart's content/layout exactly (same fields, same
/// order) so a shop's printed paper receipt and its PDF/screen receipt
/// never disagree - only the output format differs (raw ESC/POS bytes
/// for a real thermal printer here, vs. a PDF document there).
Future<Uint8List> buildThermalReceipt(ReceiptData data) async {
  final profile = await CapabilityProfile.load();
  final paperSize = data.settings.paperWidthMm <= 58
      ? PaperSize.mm58
      : PaperSize.mm80;
  final generator = Generator(paperSize, profile);
  final sale = data.sale;
  final currency = data.settings.currency;
  final bytes = <int>[];
  // The printer's normal font A: 32 characters to a line on 58 mm paper, 48 on 80 mm. Font B (2.1.2 - 2.1.7, owner
  // 2026-12-07) printed too small and cramped (owner, 2026-12-11). Set on every receipt: a printer keeps the font a
  // receipt chose until it is switched off, and older NexaPOS receipts chose font B.
  bytes.addAll(generator.setGlobalFont(PosFontType.fontA));
  final charsPerLine = paperSize == PaperSize.mm58 ? 32 : 48;
  // Every line twice as tall, same width (2.1.10, owner 2026-12-11: easier to read for customers with poor
  // eyesight). Only the height doubles, so a line still holds 32 / 48 characters and the layout stays the same.
  // The dashed lines stay normal height.
  const tall = PosStyles(height: PosTextSize.size2);
  const tallCentered = PosStyles(align: PosAlign.center, height: PosTextSize.size2);

  bytes.addAll(
    generator.text(
      data.settings.businessName.toUpperCase(),
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    ),
  );
  if (sale.isRefund) {
    bytes.addAll(
      generator.text(
        'REFUND',
        styles: const PosStyles(align: PosAlign.center, bold: true, height: PosTextSize.size2, width: PosTextSize.size2),
      ),
    );
  }
  for (final line in data.settings.receiptHeaderLines) {
    bytes.addAll(generator.text(line, styles: tallCentered));
  }
  bytes.addAll(generator.hr());
  bytes.addAll(generator.text('Receipt #: ${sale.saleNumber}', styles: tall));
  bytes.addAll(generator.text(data.dateLine, styles: tall));
  if (sale.isRefund) {
    if (data.originalSaleNumber != null) {
      bytes.addAll(generator.text('Refund of: ${data.originalSaleNumber}', styles: tall));
    }
    if ((sale.refundReason ?? '').isNotEmpty) bytes.addAll(generator.text('Reason: ${sale.refundReason}', styles: tall));
  }
  if (sale.hasPrescription) {
    bytes.addAll(generator.text('Patient: ${sale.patientName ?? ''}', styles: tall));
    bytes.addAll(
      generator.text('Prescription: ${sale.prescriptionNumber} (${sale.prescriberName ?? ''})', styles: tall),
    );
  }

  // Name / Qty / Price / Amount over the items (owner, 2026-12-11), above the dashed line (2.1.10, owner 2026-12-11)
  final table = data.itemTable(charsPerLine);
  for (final line in table.header) {
    bytes.addAll(generator.text(line, styles: const PosStyles(bold: true, height: PosTextSize.size2)));
  }
  bytes.addAll(generator.hr());
  for (final line in table.lines) {
    bytes.addAll(generator.text(line, styles: tall));
  }
  // no line between the items and the total (owner, 2026-12-10): the double-size TOTAL stands out on its own
  if (data.showsSubtotal) {
    bytes.addAll(generator.hr());
    bytes.addAll(
      _amountRow(generator, charsPerLine, 'Subtotal', sale.subtotal.format(currency: currency)),
    );
    bytes.addAll(
      _amountRow(generator, charsPerLine, 'Discount', sale.discount.format(currency: currency)),
    );
  }
  bytes.addAll(
    _amountRow(generator, charsPerLine,
      'TOTAL',
      sale.total.format(currency: currency),
      bold: true,
      doubleSize: true,
    ),
  );
  bytes.addAll(generator.hr());

  bytes.addAll(generator.text(data.paymentLine, styles: tall));
  if (sale.isRefund) {
    final split = data.refundSplit;
    if (split != null) {
      bytes.addAll(_amountRow(generator, charsPerLine, 'Cash back', split.cash.format(currency: currency)));
      bytes.addAll(_amountRow(generator, charsPerLine, 'M-Pesa back', split.mpesa.format(currency: currency)));
    }
  } else if (sale.isSplitPayment) {
    bytes.addAll(
      _amountRow(generator, charsPerLine, 'Cash received', sale.cashReceived!.format(currency: currency)),
    );
    bytes.addAll(
      _amountRow(generator, charsPerLine, 'Paid via M-Pesa', sale.gatewayPortion.format(currency: currency)),
    );
  } else if (sale.cashReceived != null) {
    bytes.addAll(
      _amountRow(generator, charsPerLine,
        'Cash received',
        sale.cashReceived!.format(currency: currency),
      ),
    );
    bytes.addAll(
      _amountRow(generator, charsPerLine,
        sale.cashWasShort ? 'Still owed' : 'Change due',
        sale.changeDueAbs!.format(currency: currency),
      ),
    );
  }
  bytes.addAll(generator.text(data.servedByLine, styles: tall));
  final saleTypeLine = data.saleTypeLine;
  if (saleTypeLine != null) bytes.addAll(generator.text(saleTypeLine, styles: tall));
  final statusLine = data.statusLine;
  if (statusLine != null) bytes.addAll(generator.text(statusLine, styles: tall));
  if (!sale.isRefund) {
    if (data.refundedTotal.cents > 0) {
      bytes.addAll(generator.text('Refunded: ${data.refundedTotal.format(currency: currency)}', styles: tall));
    }
  }
  final payTo = data.settings.receiptPaymentLine;
  if (payTo != null) {
    bytes.addAll(generator.hr());
    bytes.addAll(
      generator.text(payTo, styles: const PosStyles(align: PosAlign.center, bold: true, height: PosTextSize.size2)),
    );
  }
  bytes.addAll(generator.hr());
  bytes.addAll(generator.text(data.closingLine, styles: tallCentered));
  bytes.addAll(generator.text(supportFooter, styles: tallCentered));
  // straight under the WhatsApp line (owner, 2026-12-11; it was under the barcode from 2026-12-07)
  bytes.addAll(generator.text(poweredByLine, styles: tallCentered));

  if ((data.settings.receiptFooter ?? '').isNotEmpty) {
    bytes.addAll(generator.text(data.settings.receiptFooter!, styles: tallCentered));
  }

  bytes.addAll(generator.imageRaster(receiptBarcode(sale.saleNumber)));
  bytes.addAll(generator.feed(2));
  bytes.addAll(generator.cut());
  return Uint8List.fromList(bytes);
}

/// A fixed, sale-independent ticket so "Test print" can confirm the
/// printer is reachable and the paper width looks right before the first
/// real sale ever needs to go through it.
Future<Uint8List> buildTestTicket(int paperWidthMm) async {
  final profile = await CapabilityProfile.load();
  final paperSize = paperWidthMm <= 58 ? PaperSize.mm58 : PaperSize.mm80;
  final generator = Generator(paperSize, profile);
  final bytes = <int>[];
  bytes.addAll(
    generator.text(
      'NexaPOS',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    ),
  );
  bytes.addAll(
    generator.text(
      'Test print',
      styles: const PosStyles(align: PosAlign.center),
    ),
  );
  bytes.addAll(generator.hr());
  bytes.addAll(
    generator.text(
      'If you can read this, the printer\nis connected and set up correctly.',
    ),
  );
  bytes.addAll(generator.feed(2));
  bytes.addAll(generator.cut());
  return Uint8List.fromList(bytes);
}

/// A label at the left and its amount at the right edge, as one line of exactly [charsPerLine] characters (2.1.8:
/// columns of the printer's own grid broke "KES 500.00" over two lines once the receipt went back to font A), double
/// height like the rest of the receipt (2.1.10). TOTAL ([doubleSize]) is printed double size when it fits in half the
/// characters, else just double height.
List<int> _amountRow(
  Generator generator,
  int charsPerLine,
  String label,
  String value, {
  bool bold = false,
  bool doubleSize = false,
}) {
  final wide = doubleSize && label.length + 1 + value.length <= charsPerLine ~/ 2;
  final width = wide ? charsPerLine ~/ 2 : charsPerLine;
  final gap = width - label.length - value.length;
  return generator.text(
    '$label${' ' * (gap < 1 ? 1 : gap)}$value',
    styles: PosStyles(
      bold: bold,
      height: PosTextSize.size2,
      width: wide ? PosTextSize.size2 : PosTextSize.size1,
    ),
  );
}

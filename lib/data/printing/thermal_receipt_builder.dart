import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/foundation.dart';

import '../../features/checkout/receipt_screen.dart' show ReceiptData, wrapReceiptText;
import 'receipt_branding.dart';
import 'receipt_raster.dart';

export 'receipt_raster.dart' show ReceiptLineStyle, ReceiptPrintLayout, ReceiptPrintLine;

/// Mirrors receipt_pdf.dart's content/layout exactly (same fields, same
/// order) so a shop's printed paper receipt and its PDF/screen receipt
/// never disagree - only the output format differs (raw ESC/POS bytes
/// for a real thermal printer here, vs. a PDF document there).
///
/// 2.1.11 (owner, 2026-12-13): the lines are drawn in a clean font and sent to the printer as pictures - the same way
/// the barcode always has been - so the writing is big *and* sharp. 2.1.10 printed the printer's own letters at
/// double height, which came out blurry and stretched. If the pictures can't be drawn the receipt prints in the
/// printer's own letters at normal size ([asPictures] false prints it that way on purpose).
Future<Uint8List> buildThermalReceipt(ReceiptData data, {bool asPictures = true}) async {
  final profile = await CapabilityProfile.load();
  final paperSize = data.settings.paperWidthMm <= 58
      ? PaperSize.mm58
      : PaperSize.mm80;
  final generator = Generator(paperSize, profile);
  final bytes = <int>[];
  // The printer's normal font A (for the dashed lines and a text-only receipt). Font B (2.1.2 - 2.1.7, owner
  // 2026-12-07) printed too small and cramped (owner, 2026-12-11). Set on every receipt: a printer keeps the font a
  // receipt chose until it is switched off, and older NexaPOS receipts chose font B.
  bytes.addAll(generator.setGlobalFont(PosFontType.fontA));

  List<int>? pictures;
  if (asPictures) {
    try {
      final drawn = await drawReceiptLines(
        receiptPrintLines(data, ReceiptPrintLayout.picture(data.settings.paperWidthMm)),
        ReceiptPrintLayout.picture(data.settings.paperWidthMm),
      );
      pictures = [for (final line in drawn) ...generator.imageRaster(line, align: PosAlign.left)];
    } catch (error) {
      debugPrint('Receipt pictures could not be drawn, printing text instead: $error');
    }
  }
  bytes.addAll(
    pictures ?? _textLines(generator, receiptPrintLines(data, ReceiptPrintLayout.text(data.settings.paperWidthMm))),
  );

  bytes.addAll(generator.imageRaster(receiptBarcode(data.sale.saleNumber)));
  bytes.addAll(generator.feed(2));
  bytes.addAll(generator.cut());
  return Uint8List.fromList(bytes);
}

/// The receipt's lines as one text, one line to a line - what [buildThermalReceipt] prints (2.1.11: drawn as
/// pictures, so the printer's bytes no longer hold the words). For checking a receipt's content.
String receiptPrintText(ReceiptData data, {ReceiptPrintLayout? layout}) =>
    receiptPrintLines(data, layout ?? ReceiptPrintLayout.picture(data.settings.paperWidthMm)).join('\n');

/// The lines of the printed receipt, laid out for [layout].
List<ReceiptPrintLine> receiptPrintLines(ReceiptData data, ReceiptPrintLayout layout) {
  final sale = data.sale;
  final currency = data.settings.currency;
  final chars = layout.chars;
  final out = <ReceiptPrintLine>[];

  /// [text] as it is when it fits a line (spacing kept), else wrapped between words. On a picture receipt a line a
  /// little too long (up to a quarter) is drawn that much smaller instead - "Email: shop@example.com" stays one line -
  /// and a word too long for a line (a long e-mail address, an imported sale's number) gets a line of its own, drawn
  /// smaller to fit, rather than being cut.
  void text(String text, {ReceiptLineStyle style = ReceiptLineStyle.normal, bool centered = false, int? width}) {
    final w = width ?? chars;
    final slack = (w * ReceiptPrintLayout.shrinkSlack).floor();
    if (text.length <= w) {
      out.add(ReceiptPrintLine(text, style: style, centered: centered));
      return;
    }
    if (layout.canShrink && text.length <= slack) {
      out.add(ReceiptPrintLine(text, style: style, centered: centered, shrunk: true));
      return;
    }
    final words = text.trim().split(RegExp(r'\s+'));
    var current = <String>[];
    void flush() {
      if (current.isEmpty) return;
      for (final line in wrapReceiptText(current.join(' '), w)) {
        out.add(ReceiptPrintLine(line, style: style, centered: centered));
      }
      current = [];
    }

    for (final word in words) {
      if (layout.canShrink && word.length > w && word.length <= slack) {
        flush();
        out.add(ReceiptPrintLine(word, style: style, centered: centered, shrunk: true));
      } else {
        current.add(word);
      }
    }
    flush();
  }

  void rule() => out.add(ReceiptPrintLine('-' * chars, style: ReceiptLineStyle.rule));

  /// A label at the left and its amount at the right edge of the line, never broken (2.1.8: columns of the printer's
  /// own grid broke "KES 500.00" over two lines); the amount on a line of its own under the label if both don't fit.
  /// TOTAL ([isTotal]) is printed big when it fits a big line.
  void amount(String label, String value, {bool isTotal = false}) {
    String spread(int width) => '$label${' ' * (width - label.length - value.length)}$value';
    if (isTotal && label.length + 1 + value.length <= layout.totalChars) {
      out.add(ReceiptPrintLine(spread(layout.totalChars), style: ReceiptLineStyle.total));
      return;
    }
    if (isTotal && layout.canShrink && label.length + 1 + value.length <= chars) {
      // a big amount: as big as fits the line, still bigger than the rest ("TOTAL KES 13,390.00" on 58 mm)
      out.add(ReceiptPrintLine('$label $value', style: ReceiptLineStyle.total, shrunk: true));
      return;
    }
    final style = isTotal ? ReceiptLineStyle.heading : ReceiptLineStyle.normal;
    if (label.length + 1 + value.length <= chars) {
      out.add(ReceiptPrintLine(spread(chars), style: style));
    } else {
      out
        ..add(ReceiptPrintLine(label, style: style))
        ..add(ReceiptPrintLine(value.padLeft(chars), style: style));
    }
  }

  text(data.settings.businessName.toUpperCase(),
      style: ReceiptLineStyle.title, centered: true, width: layout.titleChars);
  if (sale.isRefund) text('REFUND', style: ReceiptLineStyle.title, centered: true, width: layout.titleChars);
  for (final line in data.settings.receiptHeaderLines) {
    text(line, centered: true);
  }
  rule();
  text(data.receiptNumberLine);
  text(data.dateLine);
  if (sale.isRefund) {
    final refundOf = data.refundOfLine;
    if (refundOf != null) text(refundOf);
    if ((sale.refundReason ?? '').isNotEmpty) text('Reason: ${sale.refundReason}');
  }
  if (sale.hasPrescription) {
    text('Patient: ${sale.patientName ?? ''}');
    text('Prescription: ${sale.prescriptionNumber} (${sale.prescriberName ?? ''})');
  }

  // Name / Qty / Price / Amount over the items (owner, 2026-12-11), above the dashed line (2.1.10, owner 2026-12-11)
  final table = data.itemTable(chars);
  for (final line in table.header) {
    out.add(ReceiptPrintLine(line, style: ReceiptLineStyle.heading));
  }
  rule();
  for (final line in table.lines) {
    out.add(ReceiptPrintLine(line));
  }
  // no line between the items and the total (owner, 2026-12-10): the big TOTAL stands out on its own
  if (data.showsSubtotal) {
    rule();
    amount('Subtotal', sale.subtotal.formatForReceipt(currency: currency));
    amount('Discount', sale.discount.formatForReceipt(currency: currency));
  }
  amount('TOTAL', sale.total.formatForReceipt(currency: currency), isTotal: true);
  rule();

  text(data.paymentLine);
  if (sale.isRefund) {
    final split = data.refundSplit;
    if (split != null) {
      amount('Cash back', split.cash.formatForReceipt(currency: currency));
      amount('M-Pesa back', split.mpesa.formatForReceipt(currency: currency));
    }
  } else if (sale.isSplitPayment) {
    amount('Cash received', sale.cashReceived!.formatForReceipt(currency: currency));
    amount('Paid via M-Pesa', sale.gatewayPortion.formatForReceipt(currency: currency));
  } else if (sale.cashReceived != null) {
    amount('Cash received', sale.cashReceived!.formatForReceipt(currency: currency));
    amount(sale.cashWasShort ? 'Still owed' : 'Change due', sale.changeDueAbs!.formatForReceipt(currency: currency));
  }
  text(data.servedByLine);
  final saleTypeLine = data.saleTypeLine;
  if (saleTypeLine != null) text(saleTypeLine);
  final statusLine = data.statusLine;
  if (statusLine != null) text(statusLine);
  if (!sale.isRefund && data.refundedTotal.cents > 0) {
    text('Refunded: ${data.refundedTotal.formatForReceipt(currency: currency)}');
  }
  final payTo = data.settings.receiptPaymentLine;
  if (payTo != null) {
    rule();
    text(payTo, style: ReceiptLineStyle.heading, centered: true);
  }
  rule();
  text(data.closingLine, centered: true);
  text(supportFooter, centered: true);
  // straight under the WhatsApp line (owner, 2026-12-11; it was under the barcode from 2026-12-07)
  text(poweredByLine, centered: true);
  if ((data.settings.receiptFooter ?? '').isNotEmpty) text(data.settings.receiptFooter!, centered: true);
  return out;
}

/// [lines] in the printer's own font A at normal size; the shop name and TOTAL double size, the headings bold.
List<int> _textLines(Generator generator, List<ReceiptPrintLine> lines) => [
      for (final line in lines)
        ...switch (line.style) {
          ReceiptLineStyle.rule => generator.hr(),
          ReceiptLineStyle.title => generator.text(
              line.text,
              styles: const PosStyles(
                align: PosAlign.center,
                bold: true,
                height: PosTextSize.size2,
                width: PosTextSize.size2,
              ),
            ),
          ReceiptLineStyle.total => generator.text(
              line.text,
              styles: const PosStyles(bold: true, height: PosTextSize.size2, width: PosTextSize.size2),
            ),
          ReceiptLineStyle.heading || ReceiptLineStyle.normal => generator.text(
              line.text,
              styles: PosStyles(
                bold: line.style == ReceiptLineStyle.heading,
                align: line.centered ? PosAlign.center : PosAlign.left,
              ),
            ),
        },
    ];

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

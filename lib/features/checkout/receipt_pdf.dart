import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'receipt_screen.dart';

import 'package:image/image.dart' as img;

import '../../data/printing/receipt_branding.dart';

/// The PDF receipt's writing size (9 until 2.1.5, then 8; back to 9 in 2.1.8: 8 was too small, owner 2026-12-11).
const receiptPdfFontSize = 9.0;

/// Mirrors the on-screen receipt layout (receipt_screen.dart's
/// _ReceiptBody) using the pdf package's own widget tree - a separate
/// set of widget classes from Flutter's, so the two can't share a
/// single widget implementation, only the same content/structure.
Future<Uint8List> buildReceiptPdf(ReceiptData data, PdfPageFormat _) async {
  final sale = data.sale;
  // As little margin as a receipt printer needs, so the receipt uses the paper's width (owner, 2026-12-07).
  const marginMm = 1.5;
  final pageFormat = PdfPageFormat(
    data.settings.paperWidthMm * PdfPageFormat.mm,
    double.infinity,
    marginAll: marginMm * PdfPageFormat.mm,
  );
  // Courier is one of the PDF spec's built-in base14 fonts - bundled in
  // the pdf package, not downloaded, so printing a receipt never needs
  // internet. PdfGoogleFonts would fetch a font file over the network
  // on first use, which defeats the point on an offline-first POS.
  final font = pw.Font.courier();
  final fontBold = pw.Font.courierBold();
  pw.Widget cell(String text, {bool bold = false, bool number = false}) => pw.Padding(
        padding: pw.EdgeInsets.only(left: number ? 4 : 0, bottom: 1),
        child: pw.Text(
          text,
          textAlign: number ? pw.TextAlign.right : pw.TextAlign.left,
          style: bold ? pw.TextStyle(font: fontBold) : null,
        ),
      );
  pw.Widget solidDivider() => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Divider(thickness: 1.4),
  );

  final doc = pw.Document();
  doc.addPage(
    pw.Page(
      pageFormat: pageFormat,
      build: (context) => pw.DefaultTextStyle(
        style: pw.TextStyle(font: font, fontSize: receiptPdfFontSize),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Text(
              data.settings.businessName.toUpperCase(),
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(font: fontBold, fontSize: 18),
            ),
            if (sale.isRefund)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 4),
                child: pw.Text(
                  'REFUND',
                  textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(font: fontBold, fontSize: 15),
                ),
              ),
            for (final line in data.settings.receiptHeaderLines) pw.Text(line, textAlign: pw.TextAlign.center),
            solidDivider(),
            pw.Text(data.receiptNumberLine),
            pw.Text(data.dateLine),
            if (sale.isRefund) ...[
              if (data.refundOfLine != null) pw.Text(data.refundOfLine!),
              if ((sale.refundReason ?? '').isNotEmpty) pw.Text('Reason: ${sale.refundReason}'),
            ],
            if (sale.hasPrescription) ...[
              pw.Text('Patient: ${sale.patientName ?? ''}'),
              pw.Text('Prescription: ${sale.prescriptionNumber} (${sale.prescriberName ?? ''})'),
            ],
            // Name / Qty / Price / Amount over the items (owner, 2026-12-11), above the line (2.1.10, owner 2026-12-11)
            pw.Table(
              columnWidths: const {
                0: pw.FlexColumnWidth(),
                1: pw.IntrinsicColumnWidth(),
                2: pw.IntrinsicColumnWidth(),
                3: pw.IntrinsicColumnWidth(),
              },
              children: [
                pw.TableRow(children: [
                  cell(ReceiptData.itemColumnLabels.name, bold: true),
                  cell(ReceiptData.itemColumnLabels.qty, bold: true, number: true),
                  cell(ReceiptData.itemColumnLabels.price, bold: true, number: true),
                  cell(ReceiptData.itemColumnLabels.amount, bold: true, number: true),
                ]),
                // the line under the labels, one piece per column so it runs across the whole table
                pw.TableRow(children: [solidDivider(), solidDivider(), solidDivider(), solidDivider()]),
                for (final row in data.itemRows)
                  pw.TableRow(children: [
                    cell(row.name),
                    cell(row.qty, number: true),
                    cell(row.price, number: true),
                    cell(row.amount, number: true),
                  ]),
              ],
            ),
            pw.SizedBox(height: 3),
            if (data.showsSubtotal) ...[
              _amountRow(
                'Subtotal',
                sale.subtotal.formatForReceipt(currency: data.settings.currency),
                font,
              ),
              _amountRow(
                'Discount',
                sale.discount.formatForReceipt(currency: data.settings.currency),
                font,
              ),
            ],
            _amountRow(
              'Total',
              sale.total.formatForReceipt(currency: data.settings.currency),
              fontBold,
              prominent: true,
            ),
            solidDivider(),
            pw.Text(data.paymentLine),
            if (sale.isRefund) ...[
              if (data.refundSplit case final split?) ...[
                _amountRow('Cash back', split.cash.formatForReceipt(currency: data.settings.currency), font),
                _amountRow('M-Pesa back', split.mpesa.formatForReceipt(currency: data.settings.currency), font),
              ],
            ] else if (sale.isSplitPayment) ...[
              _amountRow(
                'Cash received',
                sale.cashReceived!.formatForReceipt(currency: data.settings.currency),
                font,
              ),
              _amountRow(
                'Paid via M-Pesa',
                sale.gatewayPortion.formatForReceipt(currency: data.settings.currency),
                font,
              ),
            ] else if (sale.cashReceived != null) ...[
              _amountRow(
                'Cash received',
                sale.cashReceived!.formatForReceipt(currency: data.settings.currency),
                font,
              ),
              _amountRow(
                sale.cashWasShort ? 'Still owed' : 'Change due',
                sale.changeDueAbs!.formatForReceipt(currency: data.settings.currency),
                font,
              ),
            ],
            pw.Text(data.servedByLine),
            if (data.saleTypeLine case final line?) pw.Text(line),
            if (data.statusLine case final line?) pw.Text(line),
            if (!sale.isRefund) ...[
              if (data.refundedTotal.cents > 0)
                pw.Text('Refunded: ${data.refundedTotal.formatForReceipt(currency: data.settings.currency)}'),
            ],
            if (data.settings.receiptPaymentLine case final payTo?) ...[
              solidDivider(),
              pw.Text(payTo, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: fontBold)),
            ],
            solidDivider(),
            pw.Text(
              data.closingLine,
              textAlign: pw.TextAlign.center,
            ),
            pw.Text(supportFooter, textAlign: pw.TextAlign.center),
            // straight under the WhatsApp line (owner, 2026-12-11)
            pw.Text(poweredByLine, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: font, fontSize: 7)),
            if ((data.settings.receiptFooter ?? '').isNotEmpty) ...[
              pw.SizedBox(height: 4),
              pw.Text(
                data.settings.receiptFooter!,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: font, fontStyle: pw.FontStyle.italic),
              ),
            ],
            pw.SizedBox(height: 4),
            pw.Image(
              pw.MemoryImage(img.encodePng(receiptBarcode(sale.saleNumber))),
            ),
          ],
        ),
      ),
    ),
  );
  return doc.save();
}

pw.Widget _amountRow(
  String label,
  String value,
  pw.Font font, {
  bool prominent = false,
}) {
  return pw.Row(
    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
    children: [
      pw.Text(
        prominent ? label.toUpperCase() : label,
        style: pw.TextStyle(font: font, fontSize: prominent ? 13 : null),
      ),
      pw.Text(
        value,
        style: pw.TextStyle(font: font, fontSize: prominent ? 13 : null),
      ),
    ],
  );
}

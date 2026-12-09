import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../domain/entities/sale_item.dart';
import 'receipt_screen.dart';

import 'package:image/image.dart' as img;

import '../../data/printing/receipt_branding.dart';

/// The PDF receipt's writing size (was 9 until 2.1.5: a little smaller, so more fits on a line).
const receiptPdfFontSize = 8.0;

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
  const divider = '--------------------------------';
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
            pw.Text('Receipt #: ${sale.saleNumber}'),
            pw.Text(
              'Date: ${DateFormat('d MMM yyyy HH:mm').format(sale.createdAt.toLocal())}',
            ),
            if (sale.isRefund) ...[
              if (data.originalSaleNumber != null) pw.Text('Refund of: ${data.originalSaleNumber}'),
              if ((sale.refundReason ?? '').isNotEmpty) pw.Text('Reason: ${sale.refundReason}'),
            ],
            pw.Text('${data.personLabel}: ${data.cashierName}'),
            if (sale.hasPrescription) ...[
              pw.Text('Patient: ${sale.patientName ?? ''}'),
              pw.Text('Prescription: ${sale.prescriptionNumber} (${sale.prescriberName ?? ''})'),
            ],
            solidDivider(),
            for (final item in data.items) ...[
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      '${item.receiptName(mixed: mixesRetailAndWholesale(data.items))}      ${item.quantity} x ${item.unitPrice.format(currency: data.settings.currency)}',
                    ),
                  ),
                  pw.Text(
                    item.lineTotal.format(currency: data.settings.currency),
                  ),
                ],
              ),
            ],
            pw.Text(divider),
            _amountRow(
              'Subtotal',
              sale.subtotal.format(currency: data.settings.currency),
              font,
            ),
            _amountRow(
              'Discount',
              sale.discount.format(currency: data.settings.currency),
              font,
            ),
            _amountRow(
              'Total',
              sale.total.format(currency: data.settings.currency),
              fontBold,
              prominent: true,
            ),
            solidDivider(),
            pw.Text('${data.paymentLabel}: ${sale.paymentMethodLabel}'),
            if (data.mpesaReference case final reference?) pw.Text('Reference: $reference'),
            if (sale.isRefund) ...[
              if (data.refundSplit case final split?) ...[
                _amountRow('Cash back', split.cash.format(currency: data.settings.currency), font),
                _amountRow('M-Pesa back', split.mpesa.format(currency: data.settings.currency), font),
              ],
            ] else if (sale.isSplitPayment) ...[
              _amountRow(
                'Cash received',
                sale.cashReceived!.format(currency: data.settings.currency),
                font,
              ),
              _amountRow(
                'Paid via M-Pesa',
                sale.gatewayPortion.format(currency: data.settings.currency),
                font,
              ),
            ] else if (sale.cashReceived != null) ...[
              _amountRow(
                'Cash received',
                sale.cashReceived!.format(currency: data.settings.currency),
                font,
              ),
              _amountRow(
                sale.cashWasShort ? 'Still owed' : 'Change due',
                sale.changeDueAbs!.format(currency: data.settings.currency),
                font,
              ),
            ],
            if (!sale.isRefund) ...[
              pw.Text(
                'Sale type: ${saleTypeLabel(sale.saleType, data.items)}',
              ),
              pw.Text('Status: ${sale.status.toUpperCase()}'),
              if (data.refundedTotal.cents > 0)
                pw.Text('Refunded: ${data.refundedTotal.format(currency: data.settings.currency)}'),
            ],
            if (data.settings.receiptPaymentLine case final payTo?) ...[
              solidDivider(),
              pw.Text(payTo, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: fontBold)),
            ],
            solidDivider(),
            pw.Text(
              'Thank you for shopping with us!',
              textAlign: pw.TextAlign.center,
            ),
            pw.Text(supportFooter, textAlign: pw.TextAlign.center),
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
            // at the very bottom, after the barcode (owner, 2026-12-07)
            pw.Text(poweredByLine, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: font, fontSize: 7)),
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

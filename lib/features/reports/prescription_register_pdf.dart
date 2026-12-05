import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/utils/money.dart';
import '../../data/local/daos/reports_dao.dart';
import '../../domain/entities/business_settings.dart';

/// [text] in the characters the PDF's built-in fonts can draw (Latin-1): typographic quotes and dashes become their
/// plain forms, anything else outside Latin-1 a question mark - the built-in fonts throw on a character they lack, and
/// a name typed on a phone keyboard ("O’Brien") must never stop the register from printing.
String pdfSafeText(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    if (rune <= 0xFF) {
      out.writeCharCode(rune);
    } else if (rune == 0x2018 || rune == 0x2019 || rune == 0x201A || rune == 0x2032) {
      out.write("'");
    } else if (rune == 0x201C || rune == 0x201D || rune == 0x201E || rune == 0x2033) {
      out.write('"');
    } else if (rune == 0x2013 || rune == 0x2014 || rune == 0x2212) {
      out.write('-');
    } else if (rune == 0x2026) {
      out.write('...');
    } else {
      out.write('?');
    }
  }
  return out.toString();
}

/// The Prescription register (Chemist features) on A4 landscape: one row per sale made on a prescription, in the order
/// the medicines were dispensed, for the shop to keep or print.
Future<Uint8List> buildPrescriptionRegisterPdf({
  required List<PrescriptionRegisterRow> rows,
  required String periodLabel,
  required BusinessSettings settings,
  required String generatedByName,
  required DateTime generatedAt,
}) async {
  final font = pw.Font.helvetica();
  final bold = pw.Font.helveticaBold();
  final dateTime = DateFormat('d MMM yyyy HH:mm');
  final small = pw.TextStyle(font: font, fontSize: 8.5);
  final header = pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.white);
  String safe(String text) => pdfSafeText(text.trim().isEmpty ? '-' : text.trim());

  final document = pw.Document(title: 'Prescription Register', author: 'NexaPOS');
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(28),
      theme: pw.ThemeData.withFont(base: font, bold: bold),
      header: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 10),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(pdfSafeText(settings.businessName), style: pw.TextStyle(font: bold, fontSize: 14)),
                  if ((settings.address ?? '').trim().isNotEmpty)
                    pw.Text(pdfSafeText(settings.address!.trim()), style: small),
                  if ((settings.phone ?? '').trim().isNotEmpty) pw.Text(pdfSafeText(settings.phone!.trim()), style: small),
                ],
              ),
            ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text('PRESCRIPTION REGISTER', style: pw.TextStyle(font: bold, fontSize: 13)),
                pw.Text(pdfSafeText(periodLabel), style: small),
              ],
            ),
          ],
        ),
      ),
      footer: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 8),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(
                pdfSafeText('Printed ${dateTime.format(generatedAt)} by $generatedByName - NexaPOS'),
                style: pw.TextStyle(font: font, fontSize: 7.5, color: PdfColors.grey700),
              ),
            ),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: pw.TextStyle(font: font, fontSize: 7.5, color: PdfColors.grey700),
            ),
          ],
        ),
      ),
      build: (context) => [
        if (rows.isEmpty)
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 40),
            child: pw.Center(child: pw.Text('No sales on a prescription in this period.', style: small)),
          )
        else
          pw.TableHelper.fromTextArray(
            context: context,
            headers: const [
              'Date & time',
              'Sale',
              'Patient',
              'Prescriber',
              'Prescription no.',
              'Medicines sold',
              'Total',
              'Sold by',
            ],
            data: [
              for (final row in rows)
                [
                  dateTime.format(DateTime.parse(row.createdAt).toLocal()),
                  safe(row.saleNumber),
                  safe(row.patientName),
                  safe(row.prescriberName),
                  safe(row.prescriptionNumber),
                  safe(row.refundNote.isEmpty ? row.itemNames : '${row.itemNames} (${row.refundNote.toLowerCase()})'),
                  pdfSafeText(Money(row.totalCents).format(currency: settings.currency)),
                  safe(row.cashierName),
                ],
            ],
            headerStyle: header,
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey800),
            headerAlignment: pw.Alignment.centerLeft,
            cellStyle: small,
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
            cellAlignments: const {6: pw.Alignment.topRight},
            columnWidths: const {
              0: pw.FixedColumnWidth(72),
              1: pw.FixedColumnWidth(52),
              2: pw.FlexColumnWidth(2),
              3: pw.FlexColumnWidth(2),
              4: pw.FixedColumnWidth(70),
              5: pw.FlexColumnWidth(4),
              6: pw.FixedColumnWidth(58),
              7: pw.FlexColumnWidth(1.4),
            },
            border: const pw.TableBorder(
              horizontalInside: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
              bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
            ),
          ),
        pw.SizedBox(height: 10),
        pw.Text(
          '${rows.length} sale${rows.length == 1 ? '' : 's'} on a prescription.',
          style: small,
        ),
      ],
    ),
  );
  return document.save();
}

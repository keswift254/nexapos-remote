import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';

import '../../core/providers.dart';
import '../../core/utils/money.dart';
import '../../data/local/daos/reports_dao.dart';
import '../../domain/services/business_settings_service.dart';
import '../../domain/services/reports_service.dart';
import '../../domain/services/session_service.dart';
import 'prescription_register_pdf.dart';
import 'reports_screen.dart' show ReportPdfPreviewScreen, reportBusinessSettingsProvider;

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Reports > Prescription register (Chemist features; administrators and managers): every sale made on a
/// prescription in a period - when, the patient, the prescriber, the prescription number and what was sold - oldest
/// first, and printable on A4 for the shop's records. It lists what was recorded even after the switch is turned off.
class PrescriptionRegisterScreen extends ConsumerStatefulWidget {
  const PrescriptionRegisterScreen({super.key});

  @override
  ConsumerState<PrescriptionRegisterScreen> createState() => _PrescriptionRegisterScreenState();
}

class _PrescriptionRegisterScreenState extends ConsumerState<PrescriptionRegisterScreen> {
  late DateTime _start;
  late DateTime _end;
  Future<List<PrescriptionRegisterRow>>? _rows;
  bool _printing = false;

  @override
  void initState() {
    super.initState();
    final today = _dateOnly(ref.read(clockProvider).now().toLocal());
    _start = DateTime(today.year, today.month, 1);
    _end = today;
    _load();
  }

  void _load() {
    _rows = ref.read(reportsServiceProvider).prescriptionRegister(_start, _end.add(const Duration(days: 1)));
  }

  String get _periodLabel {
    final format = DateFormat('d MMM yyyy');
    return _start == _end ? format.format(_start) : '${format.format(_start)} - ${format.format(_end)}';
  }

  Future<void> _pick({required bool start}) async {
    final today = _dateOnly(ref.read(clockProvider).now().toLocal());
    final picked = await showDatePicker(
      context: context,
      initialDate: start ? _start : _end,
      firstDate: DateTime(2020),
      lastDate: today,
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        _start = _dateOnly(picked);
        if (_end.isBefore(_start)) _end = _start;
      } else {
        _end = _dateOnly(picked);
        if (_start.isAfter(_end)) _start = _end;
      }
      _load();
    });
  }

  Future<void> _print(List<PrescriptionRegisterRow> rows) async {
    if (_printing) return;
    setState(() => _printing = true);
    try {
      final bytes = await buildPrescriptionRegisterPdf(
        rows: rows,
        periodLabel: _periodLabel,
        settings: await ref.read(businessSettingsServiceProvider).get(),
        generatedByName: ref.read(sessionProvider)?.name ?? 'System Admin',
        generatedAt: ref.read(clockProvider).now().toLocal(),
      );
      final fileName = 'Prescription register ${DateFormat('d MMM yyyy').format(_start)}'
          '${_start == _end ? '' : ' - ${DateFormat('d MMM yyyy').format(_end)}'}.pdf';
      if (kIsWeb) {
        // A browser prints through its own print dialog (which can also save the PDF).
        await Printing.layoutPdf(name: fileName, onLayout: (_) => bytes);
      } else if (mounted) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ReportPdfPreviewScreen(bytes: bytes, fileName: fileName, pageWidthMm: 297),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not make the PDF: $error')));
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Widget _dateField(String label, DateTime value, VoidCallback onTap, Key key) => SizedBox(
        width: 170,
        child: InkWell(
          key: key,
          onTap: onTap,
          child: InputDecorator(
            decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
            child: Text(DateFormat('d MMM yyyy').format(value)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currency =
        ref.watch(reportBusinessSettingsProvider).maybeWhen(data: (s) => s.currency, orElse: () => 'KES');
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(onPressed: () => context.canPop() ? context.pop() : context.go('/reports')),
        title: const Text('Prescription Register'),
      ),
      body: FutureBuilder<List<PrescriptionRegisterRow>>(
        future: _rows,
        builder: (context, snapshot) {
          final rows = snapshot.data;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _dateField('From', _start, () => _pick(start: true), const Key('register-from')),
                  _dateField('To', _end, () => _pick(start: false), const Key('register-to')),
                  OutlinedButton.icon(
                    key: const Key('register-print'),
                    onPressed: rows == null || _printing ? null : () => _print(rows),
                    icon: _printing
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.picture_as_pdf_outlined),
                    label: const Text('Print / PDF'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(_periodLabel, style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              if (snapshot.hasError)
                Text('Could not read the register: ${snapshot.error}', style: TextStyle(color: theme.colorScheme.error))
              else if (rows == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: Text('No sales on a prescription in this period.')),
                )
              else ...[
                Text('${rows.length} sale${rows.length == 1 ? '' : 's'} on a prescription',
                    style: theme.textTheme.titleSmall),
                for (final row in rows) _RegisterTile(row: row, currency: currency),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _RegisterTile extends StatelessWidget {
  const _RegisterTile({required this.row, required this.currency});

  final PrescriptionRegisterRow row;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String or(String text) => text.trim().isEmpty ? '-' : text.trim();
    return Card(
      key: Key('register-${row.saleId}'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${DateFormat('d MMM yyyy HH:mm').format(DateTime.parse(row.createdAt).toLocal())}  -  ${row.saleNumber}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                Text(Money(row.totalCents).format(currency: currency), style: theme.textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 4),
            Text('Rx ${or(row.prescriptionNumber)}', style: theme.textTheme.titleSmall),
            Text('Patient: ${or(row.patientName)}'),
            Text('Prescriber: ${or(row.prescriberName)}'),
            const SizedBox(height: 4),
            Text(or(row.itemNames)),
            const SizedBox(height: 2),
            Text(
              row.refundNote.isEmpty ? 'Sold by ${or(row.cashierName)}' : 'Sold by ${or(row.cashierName)} - ${row.refundNote}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

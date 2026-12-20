import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/utils/money.dart';
import '../../data/printing/thermal_printer_service.dart';
import '../../domain/entities/business_settings.dart';
import '../../domain/entities/category.dart';
import '../../domain/entities/user_role.dart';
import '../../domain/services/business_settings_service.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/reports_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/shop_sections.dart';
import 'report_pdf.dart';

part 'reports_screen.g.dart';

@riverpod
Future<ReportData> reportData(Ref ref, DateTime start, DateTime endExclusive) {
  return ref.watch(reportsServiceProvider).reportForRange(start, endExclusive);
}

/// Shop sections (2.1.16): one section's report (or one of its categories') for a period.
final sectionReportDataProvider = FutureProvider.autoDispose
    .family<ReportData, ({DateTime start, DateTime end, ShopSection section, String? categoryId})>(
  (ref, scope) => ref.watch(reportsServiceProvider).sectionReportForRange(
        scope.start,
        scope.end,
        section: scope.section,
        categoryId: scope.categoryId,
      ),
);

/// Shop sections: the shop's categories, for the Pharmacy category picker.
final reportCategoriesProvider = FutureProvider.autoDispose<List<Category>>(
  (ref) => ref.watch(categoryServiceProvider).getAll(),
);

@riverpod
Future<BusinessSettings> reportBusinessSettings(Ref ref) {
  return ref.watch(businessSettingsServiceProvider).get();
}

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String _ordinal(int day) {
  if (day >= 11 && day <= 13) return '${day}th';
  switch (day % 10) {
    case 1:
      return '${day}st';
    case 2:
      return '${day}nd';
    case 3:
      return '${day}rd';
    default:
      return '${day}th';
  }
}

/// Port of PHP's Reports page (app/views/reports.php): 4 tabs sharing
/// the same underlying sales+expenses query, just different date
/// windows and which profit figure is emphasized. Unlike PHP's raw GET
/// form (which shows all 4 date fields at once and re-submits the
/// whole page), only the field(s) relevant to the active tab are
/// shown, and switching tabs applies immediately while editing a date
/// stays staged until "View Report" - matching the two different real
/// interactions PHP's link-tabs vs text-field-submit already implied.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String _mode = 'day';
  bool _printing = false;
  DateTime _draftDate = _dateOnly(DateTime.now());
  DateTime _draftMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _draftRangeStart = _dateOnly(DateTime.now())
      .subtract(const Duration(days: 6));
  DateTime _draftRangeEnd = _dateOnly(DateTime.now());

  String _appliedMode = 'day';
  DateTime _appliedDate = _dateOnly(DateTime.now());
  DateTime _appliedMonth = DateTime(
    DateTime.now().year,
    DateTime.now().month,
    1,
  );
  DateTime _appliedRangeStart = _dateOnly(DateTime.now())
      .subtract(const Duration(days: 6));
  DateTime _appliedRangeEnd = _dateOnly(DateTime.now());

  /// Shop sections (2.1.16): the section shown (null = the whole shop) and, in Pharmacy, one of its categories.
  ShopSection? _section;
  String? _categoryId;
  String? _categoryName;

  /// The section shown, while Shop sections are on (a switch turned off elsewhere puts the whole shop back).
  ShopSection? get _shownSection => (ref.read(shopSectionsOnProvider).value ?? false) ? _section : null;

  /// " - Pharmacy" / " - Pharmacy: Antibiotics" after the title, for the screen, the print and the PDF.
  String get _scopeSuffix {
    final section = _shownSection;
    if (section == null) return '';
    return ' - ${section.label}${_categoryId != null && _categoryName != null ? ': $_categoryName' : ''}';
  }

  void _apply() {
    setState(() {
      _appliedMode = _mode;
      _appliedDate = _draftDate;
      _appliedMonth = _draftMonth;
      _appliedRangeStart = _draftRangeStart;
      _appliedRangeEnd = _draftRangeEnd;
    });
  }

  void _selectTab(String mode) {
    setState(() => _mode = mode);
    _apply();
  }

  (DateTime, DateTime) get _range {
    switch (_appliedMode) {
      case 'month':
        final start = DateTime(_appliedMonth.year, _appliedMonth.month, 1);
        return (start, DateTime(start.year, start.month + 1, 1));
      case 'range':
        final a = _dateOnly(_appliedRangeStart);
        final b = _dateOnly(_appliedRangeEnd);
        final start = a.isBefore(b) ? a : b;
        final end = a.isBefore(b) ? b : a;
        return (start, end.add(const Duration(days: 1)));
      default: // day, expenses
        final d = _dateOnly(_appliedDate);
        return (d, d.add(const Duration(days: 1)));
    }
  }

  bool get _isMonthly => _appliedMode == 'month';

  bool get _isMultiDay => _appliedMode == 'month' || _appliedMode == 'range';

  String get _reportTitle => '$_baseReportTitle$_scopeSuffix';

  String get _baseReportTitle {
    switch (_appliedMode) {
      case 'month':
        return 'Monthly Sales Report';
      case 'range':
        return 'Selected Period Sales Report';
      case 'expenses':
        return 'Expenses Report';
      default:
        return 'Daily Sales Report';
    }
  }

  String get _periodLabel {
    switch (_appliedMode) {
      case 'month':
        return DateFormat('MMMM yyyy').format(_appliedMonth).toUpperCase();
      case 'range':
        final a = _dateOnly(_appliedRangeStart);
        final b = _dateOnly(_appliedRangeEnd);
        final start = a.isBefore(b) ? a : b;
        final end = a.isBefore(b) ? b : a;
        return '${_ordinal(start.day)} ${DateFormat('MMM yyyy').format(start)} - ${_ordinal(end.day)} ${DateFormat('MMM yyyy').format(end)}'
            .toUpperCase();
      default:
        return '${_ordinal(_appliedDate.day)} ${DateFormat('MMMM').format(_appliedDate)}'
            .toUpperCase();
    }
  }

  /// Short "22 AUG"-style label for the exported file's name - based on
  /// the report's own selected date/period, not the day it happens to
  /// be exported on, so exporting an old report doesn't get today's
  /// date stamped on it.
  String get _fileNameLabel => '$_baseFileNameLabel${_scopeSuffix.toUpperCase()}';

  String get _baseFileNameLabel {
    switch (_appliedMode) {
      case 'month':
        return DateFormat('MMM yyyy').format(_appliedMonth).toUpperCase();
      case 'range':
        final a = _dateOnly(_appliedRangeStart);
        final b = _dateOnly(_appliedRangeEnd);
        final start = a.isBefore(b) ? a : b;
        final end = a.isBefore(b) ? b : a;
        return '${DateFormat('d MMM').format(start)} - ${DateFormat('d MMM').format(end)}'
            .toUpperCase();
      default:
        return DateFormat('d MMM').format(_appliedDate).toUpperCase();
    }
  }

  Future<void> _pickDraftDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _draftDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _draftDate = picked);
      _apply(); // the report shows at once (owner, 2026-12-19) - no View Report press
    }
  }

  /// Only the year and the twelve months, no days (owner, 2026-12-19: "I don't want to see the dates JUST WANT ONLY TO
  /// SELECT THE months and year"); the report shows as soon as a month is picked.
  Future<void> _pickDraftMonth() async {
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (_) => MonthYearPickerDialog(initial: _draftMonth, first: DateTime(2020), last: DateTime.now()),
    );
    if (picked != null) {
      setState(() => _draftMonth = DateTime(picked.year, picked.month, 1));
      _apply();
    }
  }

  Future<void> _pickDraftRangeStart() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _draftRangeStart,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _draftRangeStart = picked);
      _apply();
    }
  }

  Future<void> _pickDraftRangeEnd() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _draftRangeEnd,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _draftRangeEnd = picked);
      _apply();
    }
  }

  /// Pharmacy's own categories (the ones the owner put in Pharmacy): all of Pharmacy, or one of them.
  Widget _pharmacyCategoryPicker() {
    final categories = (ref.watch(reportCategoriesProvider).value ?? const <Category>[])
        .where((c) => ShopSection.of(c.section) == ShopSection.pharmacy && c.section != null)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final chosen = categories.any((c) => c.id == _categoryId) ? _categoryId : null;
    return SizedBox(
      width: 280,
      child: DropdownButtonFormField<String?>(
        key: ValueKey('report-pharmacy-category-$chosen'),
        initialValue: chosen,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Pharmacy category',
          border: OutlineInputBorder(),
          isDense: true,
        ),
        items: [
          const DropdownMenuItem<String?>(value: null, child: Text('All of Pharmacy')),
          for (final c in categories) DropdownMenuItem<String?>(value: c.id, child: Text(c.name)),
        ],
        onChanged: (id) => setState(() {
          _categoryId = id;
          _categoryName = id == null ? null : categories.firstWhere((c) => c.id == id).name;
        }),
      ),
    );
  }

  Widget _dateField(String label, DateTime value, VoidCallback onTap, {String format = 'd MMM yyyy'}) {
    return InkWell(
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        child: Text(DateFormat(format).format(value)),
      ),
    );
  }

  Future<Uint8List> _buildPdfBytes(ReportData data) async {
    final settings = await ref.read(businessSettingsServiceProvider).get();
    final userName = ref.read(sessionProvider)?.name ?? 'System Admin';
    final timeFormat = DateFormat(_isMultiDay ? 'd MMM HH:mm' : 'HH:mm');
    return buildReportPdf(
      data: data,
      reportTitle: _reportTitle,
      periodLabel: _periodLabel,
      isMonthlyReport: _isMonthly,
      timeFormat: timeFormat,
      settings: settings,
      generatedByName: userName,
    );
  }

  Future<void> _print(ReportData data) async {
    if (_printing) return;
    setState(() => _printing = true);
    try {
      if (kIsWeb) {
        // Browsers require their own print dialog; native apps can send the
        // ESC/POS report directly to the printer configured on this device.
        final bytes = await _buildPdfBytes(data);
        await Printing.layoutPdf(
          name: 'NexaPOS $_fileNameLabel.pdf',
          onLayout: (format) => bytes,
        );
      } else {
        final settings = await ref.read(businessSettingsServiceProvider).get();
        await ref
            .read(thermalPrinterServiceProvider)
            .printReport(
              data: data,
              reportTitle: _reportTitle,
              periodLabel: _periodLabel,
              isMonthlyReport: _isMonthly,
              timeFormat: DateFormat(_isMultiDay ? 'd MMM HH:mm' : 'HH:mm'),
              settings: settings,
              generatedByName:
                  ref.read(sessionProvider)?.name ?? 'System Admin',
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Report sent to the configured thermal printer.'),
            ),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not print report: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  /// Shows the generated document before allowing the user to save it.
  Future<void> _exportPdf(ReportData data) async {
    final bytes = await _buildPdfBytes(data);
    final fileName = '$_fileNameLabel.pdf';
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ReportPdfPreviewScreen(bytes: bytes, fileName: fileName),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final range = _range;
    final sectionsOn = shopSectionsOn(ref);
    final section = sectionsOn ? _section : null;
    final dataAsync = section == null
        ? ref.watch(reportDataProvider(range.$1, range.$2))
        : ref.watch(sectionReportDataProvider(
            (start: range.$1, end: range.$2, section: section, categoryId: _categoryId),
          ));
    // A cashier sees the sales and refunds (to open a receipt, reprint it or refund it) but no totals, profit or
    // expenses, and cannot print or export the report, which carries them (see canSeeShopFigures).
    final user = ref.watch(sessionProvider);
    final showTotals = user != null && canSeeShopFigures(user.role);
    final currency = ref
        .watch(reportBusinessSettingsProvider)
        .maybeWhen(data: (s) => s.currency, orElse: () => 'KES');

    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => context.canPop() ? context.pop() : context.go('/'),
        ),
        title: const Text('Reports'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              if (_mode == 'day' || _mode == 'expenses')
                SizedBox(
                  width: 180,
                  child: _dateField('Report date', _draftDate, _pickDraftDate),
                ),
              if (_mode == 'month')
                SizedBox(
                  width: 180,
                  child: _dateField(
                    'Report month',
                    _draftMonth,
                    _pickDraftMonth,
                    format: 'MMMM yyyy',
                  ),
                ),
              if (_mode == 'range') ...[
                SizedBox(
                  width: 180,
                  child: _dateField(
                    'Start date',
                    _draftRangeStart,
                    _pickDraftRangeStart,
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: _dateField(
                    'End date',
                    _draftRangeEnd,
                    _pickDraftRangeEnd,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Daily Sales'),
                selected: _mode == 'day',
                onSelected: (_) => _selectTab('day'),
              ),
              ChoiceChip(
                label: const Text('Monthly Sales'),
                selected: _mode == 'month',
                onSelected: (_) => _selectTab('month'),
              ),
              if (showTotals)
                ChoiceChip(
                  label: const Text('Expenses'),
                  selected: _mode == 'expenses',
                  onSelected: (_) => _selectTab('expenses'),
                ),
              ChoiceChip(
                label: const Text('Selected Period'),
                selected: _mode == 'range',
                onSelected: (_) => _selectTab('range'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (showTotals) ...[
                dataAsync.maybeWhen(
                  data: (data) => OutlinedButton.icon(
                    onPressed: _printing ? null : () => _print(data),
                    icon: _printing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.print_outlined),
                    label: Text(_printing ? 'Printing...' : 'Print'),
                  ),
                  orElse: () => OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.print_outlined),
                    label: const Text('Print'),
                  ),
                ),
                dataAsync.maybeWhen(
                  data: (data) => OutlinedButton.icon(
                    onPressed: () => _exportPdf(data),
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: const Text('Export PDF'),
                  ),
                  orElse: () => OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: const Text('Export PDF'),
                  ),
                ),
              ],
            ],
          ),
          // Shop sections (2.1.16): the whole shop or one section; in Pharmacy also one of its categories.
          if (showTotals && sectionsOn) ...[
            const SizedBox(height: 12),
            Wrap(
              key: const Key('report-sections'),
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('report-section-all'),
                  label: const Text('Whole shop'),
                  selected: section == null,
                  onSelected: (_) => setState(() {
                    _section = null;
                    _categoryId = null;
                    _categoryName = null;
                  }),
                ),
                for (final s in ShopSection.values)
                  ChoiceChip(
                    key: Key('report-section-${s.code}'),
                    label: Text(s.label),
                    selected: section == s,
                    onSelected: (_) => setState(() {
                      _section = s;
                      _categoryId = null;
                      _categoryName = null;
                    }),
                  ),
              ],
            ),
            if (section == ShopSection.pharmacy) ...[
              const SizedBox(height: 12),
              _pharmacyCategoryPicker(),
            ],
          ],
          // Chemist features: the Prescription register and the Expiring soon list (only when the shop has them on).
          if (showTotals && chemistFeaturesOn(ref)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('reports-prescription-register'),
                  onPressed: () => context.push('/prescription-register'),
                  icon: const Icon(Icons.medication_outlined),
                  label: const Text('Prescription Register'),
                ),
                OutlinedButton.icon(
                  key: const Key('reports-expiring-soon'),
                  onPressed: () => context.push('/expiring-soon'),
                  icon: const Icon(Icons.event_busy),
                  label: const Text('Expiring Soon'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          Text(_reportTitle, style: Theme.of(context).textTheme.titleLarge),
          Text(_periodLabel, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          dataAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text('Failed to load report: $error'),
            ),
            data: (data) => _ReportBody(
              data: data,
              isMonthly: _isMonthly,
              isMultiDay: _isMultiDay,
              currency: currency,
              showTotals: showTotals,
              oneCategory: section != null && _categoryId != null,
            ),
          ),
        ],
      ),
    );
  }
}

class ReportPdfPreviewScreen extends StatefulWidget {
  const ReportPdfPreviewScreen({
    super.key,
    required this.bytes,
    required this.fileName,
    this.pageWidthMm = 58,
  });

  final Uint8List bytes;
  final String fileName;

  /// The page's width: a thermal roll (58 or 80) or A4 (210, 297 landscape) - sets how finely a page is drawn.
  final double pageWidthMm;

  @override
  State<ReportPdfPreviewScreen> createState() => _ReportPdfPreviewScreenState();
}

class _ReportPdfPreviewScreenState extends State<ReportPdfPreviewScreen> {
  static const _minPreviewWidth = 300.0;
  static const _maxPreviewWidth = 760.0;
  static const _zoomStep = 80.0;

  double _previewWidth = 520;

  void _zoom(double amount) {
    setState(() {
      _previewWidth = (_previewWidth + amount).clamp(
        _minPreviewWidth,
        _maxPreviewWidth,
      );
    });
  }

  Future<void> _save(BuildContext context) async {
    final uri = await FilePicker.saveFile(
      fileName: widget.fileName,
      bytes: widget.bytes,
      mimeType: 'application/pdf',
    );
    if (!context.mounted || uri == null) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Saved to ${uri.toFilePath()}')));
  }

  Future<void> _share(BuildContext context) async {
    try {
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              widget.bytes,
              mimeType: 'application/pdf',
              name: widget.fileName,
            ),
          ],
          fileNameOverrides: [widget.fileName],
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
          // Keep unsupported browsers from silently downloading a PDF
          // when the user asked to share it.
          downloadFallbackEnabled: false,
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      final message = kIsWeb
          ? 'This browser cannot share PDF files directly. Save the PDF, then attach it in the app you choose.'
          : defaultTargetPlatform == TargetPlatform.windows
          ? 'This Windows version cannot share PDF files directly. Save the PDF, then attach it in the app you choose.'
          : 'Could not open sharing for this PDF.';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF Preview'),
        actions: [
          IconButton(
            onPressed: _previewWidth > _minPreviewWidth
                ? () => _zoom(-_zoomStep)
                : null,
            icon: const Icon(Icons.zoom_out),
            tooltip: 'Zoom out',
          ),
          IconButton(
            onPressed: _previewWidth < _maxPreviewWidth
                ? () => _zoom(_zoomStep)
                : null,
            icon: const Icon(Icons.zoom_in),
            tooltip: 'Zoom in',
          ),
          IconButton(
            onPressed: () => _save(context),
            icon: const Icon(Icons.save_outlined),
            tooltip: 'Save PDF',
          ),
          IconButton(
            onPressed: () => _share(context),
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Share PDF',
          ),
        ],
      ),
      body: PdfPreview(
        key: ValueKey((_previewWidth, MediaQuery.devicePixelRatioOf(context))),
        build: (_) async => widget.bytes,
        pdfFileName: widget.fileName,
        maxPageWidth: _previewWidth,
        // Rasterize for the smallest supported roll, including high-DPI screens. An A4 page needs far fewer dots per
        // inch for the same sharpness on screen (and a whole page at 300 would be a very large picture on a phone).
        dpi: widget.pageWidthMm <= 80
            ? (_previewWidth * MediaQuery.devicePixelRatioOf(context) * 25.4 / 58).clamp(300.0, 900.0)
            : (_previewWidth * MediaQuery.devicePixelRatioOf(context) * 25.4 / widget.pageWidthMm).clamp(96.0, 300.0),
        canDebug: false,
        canChangePageFormat: false,
        canChangeOrientation: false,
        allowPrinting: false,
        allowSharing: false,
        useActions: false,
      ),
    );
  }
}

class _ReportBody extends StatelessWidget {
  final ReportData data;
  final bool isMonthly;
  final bool isMultiDay;
  final String currency;

  /// The totals, profit and expenses (see canSeeShopFigures). Without them: the sales and refunds only.
  final bool showTotals;

  /// Shop sections: the report of one category (it has no expenses of its own).
  final bool oneCategory;

  const _ReportBody({
    required this.data,
    required this.isMonthly,
    required this.isMultiDay,
    required this.currency,
    required this.showTotals,
    this.oneCategory = false,
  });

  @override
  Widget build(BuildContext context) {
    final timeFormat = DateFormat(isMultiDay ? 'd MMM HH:mm' : 'HH:mm');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!showTotals)
          Text(
            'Tap a receipt to see it, reprint it or refund it.',
            key: const Key('report-cashier-note'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (showTotals)
          Wrap(
            key: const Key('report-totals'),
            spacing: 12,
            runSpacing: 12,
            children: [
              _MetricTile(
                label: 'Paid Sales',
                value: data.salesTotal.format(currency: currency),
              ),
              if (data.refunds.isNotEmpty)
                _MetricTile(
                  label: 'Refunds',
                  value: data.refundsTotal.format(currency: currency),
                ),
              _MetricTile(
                label: 'Total Cash Received',
                value: data.cashReceivedTotal.format(currency: currency),
              ),
              _MetricTile(
                label: 'Total Paid by M-Pesa',
                value: data.mpesaTotal.format(currency: currency),
              ),
              _MetricTile(
                label: 'Total Expenses',
                value: data.expensesTotal.format(currency: currency),
              ),
              if (isMonthly)
                _MetricTile(
                  label: 'Gross Profit',
                  value: data.grossProfitTotal.format(currency: currency),
                ),
              _MetricTile(
                label: isMonthly ? 'Net Profit' : 'Grand Total',
                value: (isMonthly ? data.netProfit : data.grandTotal).format(
                  currency: currency,
                ),
              ),
              _MetricTile(
                label: 'Transactions',
                value: '${data.transactionCount}',
              ),
            ],
          ),
        // Shop sections (2.1.16): the section's sales by category
        if (showTotals && data.isSectionReport) ...[
          const SizedBox(height: 12),
          Text(
            'Each sale counts with only its items in this section, at their share of what the customer paid.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 20),
          Text('By category', key: const Key('report-by-category'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Category')),
                DataColumn(label: Text('Items'), numeric: true),
                DataColumn(label: Text('Sales'), numeric: true),
                DataColumn(label: Text('Profit'), numeric: true),
              ],
              rows: [
                for (final line in data.categoryLines)
                  DataRow(
                    key: ValueKey('report-category-${line.name}'),
                    cells: [
                      DataCell(Text(line.name)),
                      DataCell(Text('${line.quantity}')),
                      DataCell(Text(line.sales.format(currency: currency))),
                      DataCell(Text(line.profit.format(currency: currency))),
                    ],
                  ),
                if (data.categoryLines.isEmpty)
                  const DataRow(
                    cells: [
                      DataCell(Text('Nothing sold in this section in this period.')),
                      DataCell(Text('')),
                      DataCell(Text('')),
                      DataCell(Text('')),
                    ],
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        Text('Sales', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            dataRowMinHeight: 56,
            dataRowMaxHeight: 64,
            columns: const [
              DataColumn(label: Text('Receipt / item')),
              DataColumn(label: Text('Cashier')),
              DataColumn(label: Text('Type')),
              DataColumn(label: Text('Payment')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Total'), numeric: true),
              DataColumn(label: Text('Time')),
            ],
            rows: [
              for (final sale in data.sales)
                DataRow(
                  cells: [
                    DataCell(
                      Row(
                        children: [
                          const Icon(Icons.receipt_long_outlined, size: 18),
                          const SizedBox(width: 8),
                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sale.saleNumber,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if ((sale.itemNames ?? '').isNotEmpty)
                                Text(
                                  sale.itemNames!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ],
                      ),
                      onTap: () =>
                          context.push('/receipt/${sale.id}?from=reports'),
                    ),
                    DataCell(Text(sale.cashierName)),
                    DataCell(Text(sale.saleType)),
                    DataCell(Text(sale.paymentMethod)),
                    DataCell(Text(sale.statusLabel)),
                    DataCell(
                      Text(Money(sale.totalCents).format(currency: currency)),
                    ),
                    DataCell(
                      Text(
                        timeFormat.format(
                          DateTime.parse(sale.createdAt).toLocal(),
                        ),
                      ),
                    ),
                  ],
                ),
              if (data.sales.isEmpty)
                const DataRow(
                  cells: [
                    DataCell(Text('No paid sales for this period.')),
                    DataCell(Text('')),
                    DataCell(Text('')),
                    DataCell(Text('')),
                    DataCell(Text('')),
                    DataCell(Text('')),
                    DataCell(Text('')),
                  ],
                ),
            ],
          ),
        ),
        if (showTotals)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Total Paid Sales: ${data.salesTotal.format(currency: currency)}',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        if (data.refunds.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Refunds', key: const Key('report-refunds-heading'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              dataRowMinHeight: 56,
              dataRowMaxHeight: 64,
              columns: const [
                DataColumn(label: Text('Refund / items')),
                DataColumn(label: Text('Sale')),
                DataColumn(label: Text('Reason')),
                DataColumn(label: Text('Refunded by')),
                DataColumn(label: Text('Payment')),
                DataColumn(label: Text('Total'), numeric: true),
                DataColumn(label: Text('Time')),
              ],
              rows: [
                for (final refund in data.refunds)
                  DataRow(
                    cells: [
                      DataCell(
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              refund.saleNumber,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            if ((refund.itemNames ?? '').isNotEmpty)
                              Text(
                                refund.itemNames!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                        onTap: () => context.push('/receipt/${refund.id}?from=reports'),
                      ),
                      DataCell(Text(refund.originalSaleNumber ?? '-')),
                      DataCell(Text(refund.reason ?? '')),
                      DataCell(Text(refund.processedByName)),
                      DataCell(Text(refund.paymentMethod)),
                      DataCell(Text(Money(refund.totalCents).format(currency: currency))),
                      DataCell(
                        Text(
                          timeFormat.format(DateTime.parse(refund.createdAt).toLocal()),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          if (showTotals)
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Total Refunds: ${data.refundsTotal.format(currency: currency)}',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ),
        ],
        if (showTotals) ...[
          const SizedBox(height: 20),
          Text('Expenses', style: Theme.of(context).textTheme.titleMedium),
          if (oneCategory)
            Text(
              'Expenses are entered for a section, not a category: see them in the section\'s report.',
              key: const Key('report-no-category-expenses'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Item')),
                DataColumn(label: Text('Entered by')),
                DataColumn(label: Text('Total'), numeric: true),
                DataColumn(label: Text('Time')),
              ],
              rows: [
                for (final expense in data.expenses)
                  DataRow(
                    cells: [
                      DataCell(
                        Text(
                          (expense.note ?? '').isEmpty
                              ? expense.title
                              : '${expense.title} (${expense.note})',
                        ),
                      ),
                      DataCell(Text(expense.enteredByName)),
                      DataCell(
                        Text(
                          Money(expense.amountCents).format(currency: currency),
                        ),
                      ),
                      DataCell(
                        Text(
                          timeFormat.format(
                            DateTime.parse(expense.createdAt).toLocal(),
                          ),
                        ),
                      ),
                    ],
                  ),
                if (data.expenses.isEmpty)
                  const DataRow(
                    cells: [
                      DataCell(Text('No expenses for this period.')),
                      DataCell(Text('')),
                      DataCell(Text('')),
                      DataCell(Text('')),
                    ],
                  ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Total Expenses: ${data.expensesTotal.format(currency: currency)}',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const Divider(height: 32),
          if (isMonthly)
            _GrandTotalRow(
              label: 'Gross Profit',
              value: data.grossProfitTotal.format(currency: currency),
            ),
          _GrandTotalRow(
            label: isMonthly ? 'Net Profit' : 'Grand Total',
            value: (isMonthly ? data.netProfit : data.grandTotal).format(
              currency: currency,
            ),
            bold: true,
          ),
        ],
      ],
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;

  const _MetricTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 4),
            Text(
              value,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }
}

class _GrandTotalRow extends StatelessWidget {
  final String label;
  final String value;
  final bool bold;

  const _GrandTotalRow({
    required this.label,
    required this.value,
    this.bold = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleMedium
        ?.copyWith(fontWeight: bold ? FontWeight.bold : FontWeight.normal);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: style),
          Text(value, style: style),
        ],
      ),
    );
  }
}

/// Picks a month: the year with arrows either side, and the twelve months under it. Months before [first] or after [last]
/// cannot be picked. Returns the first day of the chosen month.
class MonthYearPickerDialog extends StatefulWidget {
  const MonthYearPickerDialog({super.key, required this.initial, required this.first, required this.last});

  final DateTime initial;
  final DateTime first;
  final DateTime last;

  @override
  State<MonthYearPickerDialog> createState() => _MonthYearPickerDialogState();
}

class _MonthYearPickerDialogState extends State<MonthYearPickerDialog> {
  late int _year = widget.initial.year.clamp(widget.first.year, widget.last.year);

  bool _allowed(int month) {
    final key = _year * 12 + month;
    return key >= widget.first.year * 12 + widget.first.month && key <= widget.last.year * 12 + widget.last.month;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Choose the month'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  key: const Key('month-picker-previous-year'),
                  tooltip: 'Previous year',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _year > widget.first.year ? () => setState(() => _year--) : null,
                ),
                Text('$_year', key: const Key('month-picker-year'), style: Theme.of(context).textTheme.titleLarge),
                IconButton(
                  key: const Key('month-picker-next-year'),
                  tooltip: 'Next year',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _year < widget.last.year ? () => setState(() => _year++) : null,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var month = 1; month <= 12; month++)
                  SizedBox(
                    width: 96,
                    child: _year == widget.initial.year && month == widget.initial.month
                        ? FilledButton(
                            key: Key('month-picker-$month'),
                            onPressed: _allowed(month) ? () => Navigator.pop(context, DateTime(_year, month)) : null,
                            child: Text(DateFormat('MMM').format(DateTime(2000, month))),
                          )
                        : OutlinedButton(
                            key: Key('month-picker-$month'),
                            style: OutlinedButton.styleFrom(side: BorderSide(color: scheme.outlineVariant)),
                            onPressed: _allowed(month) ? () => Navigator.pop(context, DateTime(_year, month)) : null,
                            child: Text(DateFormat('MMM').format(DateTime(2000, month))),
                          ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
    );
  }
}

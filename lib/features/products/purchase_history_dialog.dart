import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../data/local/database.dart' show StockMovement;
import '../../domain/entities/product.dart';
import '../../domain/services/stock_purchase_date.dart';

class PurchaseHistoryRow {
  const PurchaseHistoryRow(
    this.label,
    this.quantity,
    this.date, [
    this.lines = const [],
  ]);
  final String label;
  final int quantity;
  final DateTime? date;
  final List<String> lines;
}

enum PurchaseHistoryPeriod { all, date, month }

enum PurchaseHistorySort { newest, oldest, most, least }

List<PurchaseHistoryRow> filterPurchaseHistoryRows(
  List<PurchaseHistoryRow> rows, {
  String query = '',
  PurchaseHistoryPeriod period = PurchaseHistoryPeriod.all,
  DateTime? selectedDate,
  PurchaseHistorySort sort = PurchaseHistorySort.newest,
}) {
  final search = query.trim().toLowerCase();
  final result = rows.where((row) {
    if (search.isNotEmpty &&
        !row.label.toLowerCase().contains(search) &&
        !row.quantity.toString().contains(search) &&
        !row.lines.any((line) => line.toLowerCase().contains(search))) {
      return false;
    }
    if (period == PurchaseHistoryPeriod.all) return true;
    if (selectedDate == null || row.date == null) return false;
    if (row.date!.year != selectedDate.year ||
        row.date!.month != selectedDate.month) {
      return false;
    }
    return period == PurchaseHistoryPeriod.month ||
        row.date!.day == selectedDate.day;
  }).toList();
  result.sort((a, b) {
    if (sort == PurchaseHistorySort.most || sort == PurchaseHistorySort.least) {
      final quantity = a.quantity.compareTo(b.quantity);
      if (quantity != 0) {
        return sort == PurchaseHistorySort.most ? -quantity : quantity;
      }
    }
    if (a.date == null) return b.date == null ? 0 : 1;
    if (b.date == null) return -1;
    final date = a.date!.compareTo(b.date!);
    return sort == PurchaseHistorySort.oldest ? date : -date;
  });
  return result;
}

List<PurchaseHistoryRow> summarizePurchaseHistory(
  List<StockMovement> movements,
) {
  final totals = <String, int>{};
  final labels = <String, String>{};
  final dates = <String, DateTime?>{};
  final lines = <String, List<String>>{};
  for (final movement in movements) {
    if (movement.movementType != 'purchase' || movement.quantity <= 0) continue;
    final purchased = stockPurchaseDateFromNote(movement.note);
    final recorded = DateTime.tryParse(movement.createdAt)?.toLocal();
    final key =
        purchased ??
        'unknown:${recorded == null ? movement.id : DateFormat('yyyy-MM-dd').format(recorded)}';
    totals.update(
      key,
      (value) => value + movement.quantity,
      ifAbsent: () => movement.quantity,
    );
    labels[key] = purchased == null
        ? recorded == null
              ? 'Purchase date not recorded'
              : 'Recorded ${DateFormat('d MMM yyyy').format(recorded)} · purchase date not recorded'
        : DateFormat('d MMM yyyy').format(DateTime.parse(purchased));
    dates[key] = purchased == null ? recorded : DateTime.parse(purchased);
    final details = stockPurchaseDetailsFromNote(movement.note);
    final parts = <String>['${movement.quantity} units'];
    if (details.supplier?.isNotEmpty == true) {
      parts.add('Supplier: ${details.supplier}');
    }
    if (details.invoice?.isNotEmpty == true) {
      parts.add('Invoice: ${details.invoice}');
    }
    if (details.unitCostCents != null) {
      parts.add(
        'Unit cost: KES ${(details.unitCostCents! / 100).toStringAsFixed(2)}',
      );
    }
    lines.putIfAbsent(key, () => []).add(parts.join(' · '));
  }
  final keys = totals.keys.toList()
    ..sort((a, b) {
      final aUnknown = a.startsWith('unknown:');
      final bUnknown = b.startsWith('unknown:');
      if (aUnknown != bUnknown) return aUnknown ? 1 : -1;
      return b.compareTo(a);
    });
  return [
    for (final key in keys)
      PurchaseHistoryRow(labels[key]!, totals[key]!, dates[key], lines[key]!),
  ];
}

class PurchaseHistoryDialog extends ConsumerStatefulWidget {
  const PurchaseHistoryDialog({super.key, required this.product});

  final Product product;

  @override
  ConsumerState<PurchaseHistoryDialog> createState() =>
      _PurchaseHistoryDialogState();
}

class _PurchaseHistoryDialogState extends ConsumerState<PurchaseHistoryDialog> {
  late final Future<List<StockMovement>> _movements;
  String _query = '';
  PurchaseHistoryPeriod _period = PurchaseHistoryPeriod.all;
  PurchaseHistorySort _sort = PurchaseHistorySort.newest;
  DateTime? _selectedDate;

  @override
  void initState() {
    super.initState();
    _movements = ref
        .read(appDatabaseProvider)
        .stockMovementsDao
        .forProduct(widget.product.id);
  }

  Future<void> _selectPeriod(PurchaseHistoryPeriod period) async {
    if (period == PurchaseHistoryPeriod.all) {
      setState(() => _period = period);
      return;
    }
    final date = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      initialDatePickerMode: period == PurchaseHistoryPeriod.month
          ? DatePickerMode.year
          : DatePickerMode.day,
    );
    if (date != null && mounted) {
      setState(() {
        _period = period;
        _selectedDate = date;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Purchase history: ${widget.product.name}'),
    content: SizedBox(
      width: 480,
      height: MediaQuery.sizeOf(context).height * 0.65,
      child: Column(
        children: [
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search date or quantity',
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final period in PurchaseHistoryPeriod.values)
                ChoiceChip(
                  label: Text(switch (period) {
                    PurchaseHistoryPeriod.all => 'All dates',
                    PurchaseHistoryPeriod.date => 'Date',
                    PurchaseHistoryPeriod.month => 'Month',
                  }),
                  selected: _period == period,
                  onSelected: (_) => _selectPeriod(period),
                ),
            ],
          ),
          if (_period != PurchaseHistoryPeriod.all && _selectedDate != null)
            TextButton(
              onPressed: () => _selectPeriod(_period),
              child: Text(
                _period == PurchaseHistoryPeriod.month
                    ? DateFormat('MMMM yyyy').format(_selectedDate!)
                    : DateFormat('d MMM yyyy').format(_selectedDate!),
              ),
            ),
          DropdownButton<PurchaseHistorySort>(
            value: _sort,
            isExpanded: true,
            items: const [
              DropdownMenuItem(
                value: PurchaseHistorySort.newest,
                child: Text('Newest first'),
              ),
              DropdownMenuItem(
                value: PurchaseHistorySort.oldest,
                child: Text('Oldest first'),
              ),
              DropdownMenuItem(
                value: PurchaseHistorySort.most,
                child: Text('Most stock first'),
              ),
              DropdownMenuItem(
                value: PurchaseHistorySort.least,
                child: Text('Least stock first'),
              ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _sort = value);
            },
          ),
          Expanded(
            child: FutureBuilder<List<StockMovement>>(
              future: _movements,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Text('Could not load purchase history.');
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final rows = filterPurchaseHistoryRows(
                  summarizePurchaseHistory(snapshot.data!),
                  query: _query,
                  period: _period,
                  selectedDate: _selectedDate,
                  sort: _sort,
                );
                if (rows.isEmpty) {
                  return const Center(
                    child: Text('No purchases match these filters.'),
                  );
                }
                return ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    return ExpansionTile(
                      title: Text(row.label),
                      subtitle: Text('${row.quantity} purchased'),
                      children: [
                        for (final line in row.lines)
                          ListTile(title: Text(line)),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );
}

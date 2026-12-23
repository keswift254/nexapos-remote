import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../domain/entities/product.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/stock_service.dart';
import '../../domain/services/stock_purchase_date.dart';
import 'expiry_date_field.dart';
import 'purchase_history_dialog.dart';

/// Port of PHP's "Adjust Stock" form: a free-form signed delta, always
/// logged as movement_type 'adjustment' (as opposed to the 'sale'/
/// 'purchase'/'return' types written by other flows).
class StockAdjustmentSheet extends ConsumerStatefulWidget {
  final Product product;

  const StockAdjustmentSheet({super.key, required this.product});

  @override
  ConsumerState<StockAdjustmentSheet> createState() =>
      _StockAdjustmentSheetState();
}

class _StockAdjustmentSheetState extends ConsumerState<StockAdjustmentSheet> {
  final _deltaController = TextEditingController();
  final _noteController = TextEditingController();
  final _supplierController = TextEditingController();
  final _invoiceController = TextEditingController();
  final _unitCostController = TextEditingController();
  // Chemist features: the batch and expiry of stock coming in
  final _batchController = TextEditingController();
  final _expiryController = TextEditingController();
  bool _submitting = false;
  bool _recordPurchase = true;
  late DateTime _purchaseDate;
  String? _error;

  @override
  void initState() {
    super.initState();
    _purchaseDate = ref.read(clockProvider).now().toLocal();
    _deltaController.addListener(() => setState(() {}));
  }

  Future<void> _choosePurchaseDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _purchaseDate,
      firstDate: DateTime(2000),
      lastDate: ref.read(clockProvider).now().toLocal(),
    );
    if (picked != null && mounted) setState(() => _purchaseDate = picked);
  }

  @override
  void dispose() {
    _deltaController.dispose();
    _noteController.dispose();
    _supplierController.dispose();
    _invoiceController.dispose();
    _unitCostController.dispose();
    _batchController.dispose();
    _expiryController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // Chemist features: no quantity but an expiry = give the stock on the shelf that expiry (2.1.6)
    if (_deltaController.text.trim().isEmpty &&
        chemistFeaturesOn(ref) &&
        _expiryController.text.trim().isNotEmpty) {
      await _redate();
      return;
    }
    final delta = int.tryParse(_deltaController.text.trim());
    if (delta == null || delta == 0) {
      setState(
        () => _error =
            'Enter a nonzero whole number (use a minus sign to reduce stock).',
      );
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final userId = ref.read(sessionProvider)?.id;
    // only stock coming in has a batch; the fields are shown only while Chemist features are on
    final batchToo = delta > 0 && chemistFeaturesOn(ref);
    final purchase = delta > 0 && _recordPurchase;
    final costText = _unitCostController.text.trim();
    final cost = costText.isEmpty ? null : double.tryParse(costText);
    if (purchase &&
        costText.isNotEmpty &&
        (cost == null || cost < 0 || cost > 1000000)) {
      setState(() {
        _submitting = false;
        _error = 'Enter a valid unit cost in KES.';
      });
      return;
    }
    final result = await ref
        .read(stockServiceProvider)
        .applyMovement(
          productId: widget.product.id,
          movementType: purchase ? 'purchase' : 'adjustment',
          delta: delta,
          note: _noteController.text.trim().isEmpty
              ? null
              : _noteController.text.trim(),
          userId: userId,
          batchNumber: batchToo ? _batchController.text : null,
          expiryDate: batchToo
              ? expiryDateForStorage(_expiryController.text)
              : null,
          purchaseDate: purchase ? _purchaseDate : null,
          supplier: purchase ? _supplierController.text : null,
          invoice: purchase ? _invoiceController.text : null,
          unitCostCents: purchase && cost != null ? (cost * 100).round() : null,
        );

    result.when(
      ok: (_) {
        if (mounted) Navigator.of(context).pop();
      },
      failure: (message) => setState(() {
        _submitting = false;
        _error = message;
      }),
    );
  }

  Future<void> _redate() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final result = await ref
        .read(stockServiceProvider)
        .redateShelfStock(
          productId: widget.product.id,
          expiryDate: expiryDateForStorage(_expiryController.text),
          batchNumber: _batchController.text,
          userId: ref.read(sessionProvider)?.id,
        );
    result.when(
      ok: (_) {
        if (mounted) Navigator.of(context).pop();
      },
      failure: (message) => setState(() {
        _submitting = false;
        _error = message;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final adding = (int.tryParse(_deltaController.text.trim()) ?? 0) > 0;
    return Padding(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 24,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Adjust stock: ${widget.product.name}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text('Currently ${widget.product.stockQty} in stock'),
            FutureBuilder(
              future: ref
                  .read(appDatabaseProvider)
                  .stockMovementsDao
                  .latestPurchaseForProduct(widget.product.id),
              builder: (context, snapshot) {
                final movement = snapshot.data;
                if (movement == null) return const SizedBox.shrink();
                final recorded = stockPurchaseDateFromNote(movement.note);
                final date = recorded == null
                    ? null
                    : DateTime.tryParse(recorded);
                if (date == null) return const SizedBox.shrink();
                return Text(
                  'Last purchased: ${DateFormat('d MMM yyyy').format(date)}',
                );
              },
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) =>
                      PurchaseHistoryDialog(product: widget.product),
                ),
                icon: const Icon(Icons.history),
                label: const Text('View purchase history'),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _deltaController,
              decoration: InputDecoration(
                labelText: 'Change in quantity',
                helperText: chemistFeaturesOn(ref)
                    ? 'Positive to add stock, negative to remove (e.g. -3).\n'
                          'Leave empty to only change the expiry of the ${widget.product.stockQty} in stock.'
                    : 'Positive to add stock, negative to remove (e.g. -3)',
                helperMaxLines: 2,
              ),
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              autofocus: true,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteController,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
            ),
            if (adding) ...[
              const SizedBox(height: 12),
              Wrap(
                key: const Key('stock-entry-type'),
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Purchased stock'),
                    selected: _recordPurchase,
                    onSelected: _submitting
                        ? null
                        : (_) => setState(() => _recordPurchase = true),
                  ),
                  ChoiceChip(
                    label: const Text('Stock correction'),
                    selected: !_recordPurchase,
                    onSelected: _submitting
                        ? null
                        : (_) => setState(() => _recordPurchase = false),
                  ),
                ],
              ),
              if (_recordPurchase) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('purchase-date'),
                  onPressed: _submitting ? null : _choosePurchaseDate,
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    'Date of purchase: ${DateFormat('d MMM yyyy').format(_purchaseDate)}',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _supplierController,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'Supplier (optional)',
                  ),
                ),
                TextField(
                  controller: _invoiceController,
                  maxLength: 80,
                  decoration: const InputDecoration(
                    labelText: 'Invoice or delivery note (optional)',
                  ),
                ),
                TextField(
                  controller: _unitCostController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Unit cost (KES, optional)',
                  ),
                ),
              ],
            ],
            if (chemistFeaturesOn(ref)) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('adjust-batch'),
                      controller: _batchController,
                      decoration: const InputDecoration(
                        labelText: 'Batch number (optional)',
                        helperText: 'Of the stock coming in, or on the shelf',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ExpiryDateField(
                      key: const Key('adjust-expiry'),
                      controller: _expiryController,
                    ),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _submitting ? null : _submit,
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      adding && _recordPurchase
                          ? 'Record purchase'
                          : 'Apply adjustment',
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

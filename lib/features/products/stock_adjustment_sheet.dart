import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/entities/product.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/stock_service.dart';
import 'expiry_date_field.dart';

/// Port of PHP's "Adjust Stock" form: a free-form signed delta, always
/// logged as movement_type 'adjustment' (as opposed to the 'sale'/
/// 'purchase'/'return' types written by other flows).
class StockAdjustmentSheet extends ConsumerStatefulWidget {
  final Product product;

  const StockAdjustmentSheet({super.key, required this.product});

  @override
  ConsumerState<StockAdjustmentSheet> createState() => _StockAdjustmentSheetState();
}

class _StockAdjustmentSheetState extends ConsumerState<StockAdjustmentSheet> {
  final _deltaController = TextEditingController();
  final _noteController = TextEditingController();
  // Chemist features: the batch and expiry of stock coming in
  final _batchController = TextEditingController();
  final _expiryController = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _deltaController.dispose();
    _noteController.dispose();
    _batchController.dispose();
    _expiryController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // Chemist features: no quantity but an expiry = give the stock on the shelf that expiry (2.1.6)
    if (_deltaController.text.trim().isEmpty && chemistFeaturesOn(ref) && _expiryController.text.trim().isNotEmpty) {
      await _redate();
      return;
    }
    final delta = int.tryParse(_deltaController.text.trim());
    if (delta == null || delta == 0) {
      setState(() => _error = 'Enter a nonzero whole number (use a minus sign to reduce stock).');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final userId = ref.read(sessionProvider)?.id;
    // only stock coming in has a batch; the fields are shown only while Chemist features are on
    final batchToo = delta > 0 && chemistFeaturesOn(ref);
    final result = await ref.read(stockServiceProvider).applyMovement(
          productId: widget.product.id,
          movementType: 'adjustment',
          delta: delta,
          note: _noteController.text.trim().isEmpty ? null : _noteController.text.trim(),
          userId: userId,
          batchNumber: batchToo ? _batchController.text : null,
          expiryDate: batchToo ? expiryDateForStorage(_expiryController.text) : null,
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
    final result = await ref.read(stockServiceProvider).redateShelfStock(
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
    return Padding(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 24,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Adjust stock: ${widget.product.name}', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('Currently ${widget.product.stockQty} in stock'),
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
                Expanded(child: ExpiryDateField(key: const Key('adjust-expiry'), controller: _expiryController)),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: _submitting
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Apply adjustment'),
          ),
        ],
      ),
    );
  }
}

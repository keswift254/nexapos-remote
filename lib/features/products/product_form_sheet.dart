import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../../core/utils/money.dart';
import '../../domain/entities/product.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/product_service.dart';
import '../../domain/services/stock_service.dart' show expiryDateForStorage;
import 'expiry_date_field.dart';
import 'products_screen.dart';

/// One pack being edited on the product form (Chemist features).
class _PackRow {
  _PackRow([ProductPack? pack])
      : name = TextEditingController(text: pack?.name ?? ''),
        units = TextEditingController(text: pack == null ? '' : '${pack.units}'),
        retail = TextEditingController(text: pack?.retailPrice.toMajorDouble.toStringAsFixed(2) ?? ''),
        wholesale = TextEditingController(
            text: pack == null || pack.wholesalePrice.isZero ? '' : pack.wholesalePrice.toMajorDouble.toStringAsFixed(2));

  final TextEditingController name;
  final TextEditingController units;
  final TextEditingController retail;
  final TextEditingController wholesale;

  void dispose() {
    name.dispose();
    units.dispose();
    retail.dispose();
    wholesale.dispose();
  }
}

/// Shared add/edit form. Initial stock quantity is only collected when
/// creating a new product - editing never touches stock_qty, matching
/// the invariant that only StockService.applyMovement() may write it
/// (see ProductRepository.update's doc comment).
class ProductFormSheet extends ConsumerStatefulWidget {
  final Product? existing;

  const ProductFormSheet({super.key, this.existing});

  @override
  ConsumerState<ProductFormSheet> createState() => _ProductFormSheetState();
}

class _ProductFormSheetState extends ConsumerState<ProductFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final _nameController = TextEditingController(text: widget.existing?.name);
  late final _retailController =
      TextEditingController(text: widget.existing?.retailPrice.toMajorDouble.toStringAsFixed(2));
  late final _wholesaleController =
      TextEditingController(text: widget.existing?.wholesalePrice.toMajorDouble.toStringAsFixed(2));
  late final _costController =
      TextEditingController(text: widget.existing?.costPrice.toMajorDouble.toStringAsFixed(2));
  late final _reorderController =
      TextEditingController(text: (widget.existing?.reorderLevel ?? 0).toString());
  late final _barcodeController = TextEditingController(text: widget.existing?.barcode);
  final _initialStockController = TextEditingController(text: '0');
  // Chemist features
  late bool _prescriptionOnly = widget.existing?.prescriptionOnly ?? false;
  late final List<_PackRow> _packs = [for (final pack in widget.existing?.packs ?? const <ProductPack>[]) _PackRow(pack)];
  final _openingBatchController = TextEditingController();
  final _openingExpiryController = TextEditingController();
  String? _categoryId;
  String? _imagePath;
  bool _submitting = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _categoryId = widget.existing?.categoryId;
    _imagePath = widget.existing?.imagePath;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _retailController.dispose();
    _wholesaleController.dispose();
    _costController.dispose();
    _reorderController.dispose();
    _barcodeController.dispose();
    _initialStockController.dispose();
    for (final row in _packs) {
      row.dispose();
    }
    _openingBatchController.dispose();
    _openingExpiryController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final docsDir = await getApplicationDocumentsDirectory();
    final productImagesDir = Directory(p.join(docsDir.path, 'product_images'));
    if (!await productImagesDir.exists()) {
      await productImagesDir.create(recursive: true);
    }
    final destination = p.join(
      productImagesDir.path,
      '${DateTime.now().millisecondsSinceEpoch}${p.extension(picked.path)}',
    );
    await File(picked.path).copy(destination);
    setState(() => _imagePath = destination);
  }

  Money? _parseMoney(String text) {
    final value = double.tryParse(text.trim());
    return value == null ? null : Money.fromMajor(value);
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_categoryId == null) {
      setState(() => _error = 'Select a category.');
      return;
    }
    final retail = _parseMoney(_retailController.text);
    final wholesale = _parseMoney(_wholesaleController.text) ?? const Money.zero();
    final cost = _parseMoney(_costController.text) ?? const Money.zero();
    if (retail == null) {
      setState(() => _error = 'Enter a valid retail price.');
      return;
    }
    // Chemist features: what the form shows only while the switch is on - left as the product has it otherwise.
    final chemistOn = chemistFeaturesOn(ref);
    final packs = <ProductPack>[];
    if (chemistOn) {
      for (final row in _packs) {
        final units = int.tryParse(row.units.text.trim());
        final packRetail = _parseMoney(row.retail.text);
        final packWholesale = row.wholesale.text.trim().isEmpty ? const Money.zero() : _parseMoney(row.wholesale.text);
        final label = row.name.text.trim().isEmpty ? 'each pack' : 'the ${row.name.text.trim()}';
        if (units == null) {
          setState(() => _error = 'Enter how many single units are in $label.');
          return;
        }
        if (packRetail == null) {
          setState(() => _error = 'Enter a valid price for $label.');
          return;
        }
        if (packWholesale == null) {
          setState(() => _error = 'Enter a valid wholesale price for $label, or leave it empty.');
          return;
        }
        packs.add(ProductPack(name: row.name.text, units: units, retailPrice: packRetail, wholesalePrice: packWholesale));
      }
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final service = ref.read(productServiceProvider);
    final result = _isEdit
        ? await service.update(
            id: widget.existing!.id,
            name: _nameController.text,
            categoryId: _categoryId!,
            retailPrice: retail,
            wholesalePrice: wholesale,
            costPrice: cost,
            reorderLevel: int.tryParse(_reorderController.text) ?? 0,
            imagePath: _imagePath,
            barcode: _barcodeController.text,
            prescriptionOnly: chemistOn ? _prescriptionOnly : null,
            packs: chemistOn ? packs : null,
          )
        : await service.create(
            name: _nameController.text,
            categoryId: _categoryId!,
            retailPrice: retail,
            wholesalePrice: wholesale,
            costPrice: cost,
            reorderLevel: int.tryParse(_reorderController.text) ?? 0,
            initialStockQty: int.tryParse(_initialStockController.text) ?? 0,
            imagePath: _imagePath,
            barcode: _barcodeController.text,
            prescriptionOnly: chemistOn && _prescriptionOnly,
            packs: packs,
            openingBatchNumber: chemistOn ? _openingBatchController.text : null,
            openingExpiryDate: chemistOn ? expiryDateForStorage(_openingExpiryController.text) : null,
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

  Widget _packRow(int index, _PackRow row) => Padding(
        key: ValueKey(row),
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                key: Key('pack-name-$index'),
                controller: row.name,
                maxLength: ProductPack.maxNameLength,
                decoration: const InputDecoration(labelText: 'Pack', hintText: 'Strip', counterText: ''),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextField(
                key: Key('pack-units-$index'),
                controller: row.units,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Units in it'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: TextField(
                key: Key('pack-price-$index'),
                controller: row.retail,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Price'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: TextField(
                key: Key('pack-wholesale-$index'),
                controller: row.wholesale,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Wholesale'),
              ),
            ),
            IconButton(
              key: Key('pack-remove-$index'),
              tooltip: 'Remove this pack',
              icon: const Icon(Icons.close),
              onPressed: () {
                final removed = _packs[index];
                setState(() => _packs.removeAt(index));
                // its fields let go of the controllers only once the form has been built without them
                WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
              },
            ),
          ],
        ),
      );

  /// Chemist features on the form: prescription-only, the packs, and (a new product) the opening stock's batch.
  List<Widget> _chemistFields(BuildContext context) => [
        const SizedBox(height: 16),
        const Divider(),
        SwitchListTile(
          key: const Key('product-prescription-only'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Prescription-only medicine'),
          subtitle: const Text('The till asks for the patient, the prescriber and the prescription number.'),
          value: _prescriptionOnly,
          onChanged: (value) => setState(() => _prescriptionOnly = value),
        ),
        const SizedBox(height: 8),
        Text('Sold in packs too', style: Theme.of(context).textTheme.titleSmall),
        Text(
          'The prices and stock above are for one single unit (one tablet). A pack is a number of units at its own '
          'price - selling one takes its units off the stock.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        for (var i = 0; i < _packs.length; i++) _packRow(i, _packs[i]),
        if (_packs.length < maxPacksPerProduct)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('pack-add'),
              onPressed: () => setState(() => _packs.add(_PackRow())),
              icon: const Icon(Icons.add),
              label: const Text('Add a pack'),
            ),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(productFormCategoriesProvider);
    final chemistOn = chemistFeaturesOn(ref);

    return Padding(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 24,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_isEdit ? 'Edit product' : 'Add product', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              Center(
                child: GestureDetector(
                  onTap: _pickImage,
                  child: CircleAvatar(
                    radius: 40,
                    backgroundImage: _imagePath != null ? FileImage(File(_imagePath!)) : null,
                    child: _imagePath == null ? const Icon(Icons.add_a_photo) : null,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(labelText: 'Product name'),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter a name' : null,
              ),
              const SizedBox(height: 12),
              categoriesAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text('Failed to load categories: $e'),
                data: (categories) => DropdownButtonFormField<String>(
                  initialValue: _categoryId,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: categories
                      .where((c) => c.isActive)
                      .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                      .toList(),
                  onChanged: (id) => setState(() => _categoryId = id),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _retailController,
                      decoration: const InputDecoration(labelText: 'Retail price'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _wholesaleController,
                      decoration: const InputDecoration(labelText: 'Wholesale price'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _costController,
                      decoration: const InputDecoration(labelText: 'Cost price'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _reorderController,
                      decoration: const InputDecoration(labelText: 'Reorder level'),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _barcodeController,
                decoration: const InputDecoration(
                  labelText: 'Barcode (optional)',
                  helperText: 'Scan it here, or type it in - lets this product be added to a sale by scanning.',
                ),
                keyboardType: TextInputType.number,
                // Retail barcodes (EAN-8/13, UPC-A/E) are digits-only -
                // restricting input to that both matches what a scanner
                // actually sends and rules out a stray letter/symbol
                // typo that would silently make this barcode unscannable.
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
              if (!_isEdit) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: _initialStockController,
                  decoration: const InputDecoration(labelText: 'Initial stock quantity'),
                  keyboardType: TextInputType.number,
                ),
                if (chemistOn) ...[
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('opening-batch'),
                          controller: _openingBatchController,
                          decoration: const InputDecoration(labelText: 'Batch number (optional)'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: ExpiryDateField(key: const Key('opening-expiry'), controller: _openingExpiryController)),
                    ],
                  ),
                ],
              ],
              if (chemistOn) ..._chemistFields(context),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_isEdit ? 'Save changes' : 'Create product'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

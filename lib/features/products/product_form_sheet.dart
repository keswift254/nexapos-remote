import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../../core/providers.dart';
import '../../core/utils/money.dart';
import '../../data/local/database.dart' show AppDatabase;
import '../../domain/entities/product.dart';
import '../../domain/services/chemist_pricing.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/entities/category.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/product_service.dart';
import '../../domain/services/stock_service.dart' show expiryDateForStorage;
import '../../domain/services/stock_purchase_date.dart';
import 'expiry_date_field.dart';
import 'shelf_expiry.dart';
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

/// The one row of local_safety_state that keeps a product being added (this device only, never synced), so leaving the
/// form - going back, or the app closing - does not lose what was typed (owner, 2026-12-07). Cleared once it is created.
const productFormDraftKey = 'product_form_draft';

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
  late DateTime _openingPurchaseDate;
  String? _categoryId;
  String? _imagePath;
  bool _submitting = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  // The draft of a new product (see [productFormDraftKey]).
  AppDatabase? _db;
  String? _queuedDraft; // the next draft to write ('' = none: delete it)
  String? _writtenDraft;
  bool _writingDraft = false;
  bool _created = false;
  bool _draftRestored = false;
  int _restoreCount = 0; // a new key for the category list when a draft fills it in

  @override
  void initState() {
    super.initState();
    _openingPurchaseDate = ref.read(clockProvider).now().toLocal();
    _categoryId = widget.existing?.categoryId;
    _imagePath = widget.existing?.imagePath;
    if (!_isEdit) {
      _db = ref.read(appDatabaseProvider);
      for (final controller in _draftControllers) {
        controller.addListener(_draftChanged);
      }
      unawaited(_restoreDraft());
    }
  }

  List<TextEditingController> get _draftControllers => [
        _nameController,
        _retailController,
        _wholesaleController,
        _costController,
        _reorderController,
        _barcodeController,
        _initialStockController,
        _openingBatchController,
        _openingExpiryController,
        for (final row in _packs) ...[row.name, row.units, row.retail, row.wholesale],
      ];

  _PackRow _newPack() {
    final row = _PackRow();
    if (!_isEdit) {
      for (final controller in [row.name, row.units, row.retail, row.wholesale]) {
        controller.addListener(_draftChanged);
      }
    }
    return row;
  }

  /// setState that also keeps the draft up to date.
  /// Makes a new category from the form and picks it. A name already there (also a disabled one, or in other capitals)
  /// is picked instead of made twice - two categories of one name would both sync to every till.
  Future<void> _newCategory(List<Category> categories) async {
    final name = await showDialog<String>(context: context, builder: (_) => const _NewCategoryDialog());
    if (!mounted || name == null || name.trim().isEmpty) return;
    final wanted = name.trim().toLowerCase();
    final service = ref.read(categoryServiceProvider);
    Category? match;
    for (final c in categories) {
      if (c.name.trim().toLowerCase() == wanted) match = c;
    }
    String? message;
    if (match != null) {
      if (!match.isActive) await service.setActive(match.id, true);
      message = '"${match.name}" is already a category - it is picked.';
    } else {
      final result = await service.create(name);
      if (!mounted) return;
      result.when(
        ok: (category) => match = category,
        failure: (error) => message = error,
      );
    }
    if (!mounted) return;
    ref.invalidate(productFormCategoriesProvider);
    if (match != null) {
      final picked = match!;
      _change(() {
        _categoryId = picked.id;
        _restoreCount++;
        _error = null;
      });
    }
    if (message != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message!)));
    }
  }

  void _change(VoidCallback fn) {
    setState(fn);
    _draftChanged();
  }

  bool _isBlank(TextEditingController c, [String empty = '']) => c.text.trim().isEmpty || c.text.trim() == empty;

  /// The form as a draft, or null when nothing has been filled in.
  String? _draftJson() {
    final untouched = _isBlank(_nameController) &&
        _isBlank(_retailController) &&
        _isBlank(_wholesaleController) &&
        _isBlank(_costController) &&
        _isBlank(_reorderController, '0') &&
        _isBlank(_barcodeController) &&
        _isBlank(_initialStockController, '0') &&
        _isBlank(_openingBatchController) &&
        _isBlank(_openingExpiryController) &&
        _categoryId == null &&
        _imagePath == null &&
        !_prescriptionOnly &&
        _packs.isEmpty;
    if (untouched) return null;
    return jsonEncode({
      'name': _nameController.text,
      'categoryId': _categoryId,
      'retail': _retailController.text,
      'wholesale': _wholesaleController.text,
      'cost': _costController.text,
      'reorder': _reorderController.text,
      'barcode': _barcodeController.text,
      'initialStock': _initialStockController.text,
      'imagePath': _imagePath,
      'prescriptionOnly': _prescriptionOnly,
      'packs': [
        for (final row in _packs)
          {'name': row.name.text, 'units': row.units.text, 'retail': row.retail.text, 'wholesale': row.wholesale.text},
      ],
      'batch': _openingBatchController.text,
      'expiry': _openingExpiryController.text,
      'purchaseDate': stockPurchaseDateIso(_openingPurchaseDate),
    });
  }

  void _draftChanged() {
    if (_isEdit || _created || !mounted) return;
    _queueDraft(_draftJson() ?? '');
  }

  /// Writes the newest draft, one write at a time (a write still running when the form closes finishes on its own).
  void _queueDraft(String draft) {
    _queuedDraft = draft;
    if (!_writingDraft) unawaited(_writeDrafts());
  }

  Future<void> _writeDrafts() async {
    final db = _db;
    if (db == null) return;
    _writingDraft = true;
    try {
      while (_queuedDraft != null) {
        final draft = _queuedDraft!;
        _queuedDraft = null;
        if (draft == _writtenDraft) continue;
        if (draft.isEmpty) {
          await db.customStatement("DELETE FROM local_safety_state WHERE id='$productFormDraftKey'");
        } else {
          await db.customStatement(
            "INSERT OR REPLACE INTO local_safety_state(id,value) VALUES('$productFormDraftKey',?)",
            [draft],
          );
        }
        _writtenDraft = draft;
      }
    } catch (_) {
      // best effort: a draft that cannot be kept must never stop the product being added
    } finally {
      _writingDraft = false;
    }
  }

  /// Fills a new product's form in from its draft - only while nothing has been typed yet.
  Future<void> _restoreDraft() async {
    try {
      final row = await _db!
          .customSelect("SELECT value FROM local_safety_state WHERE id='$productFormDraftKey'")
          .getSingleOrNull();
      if (row == null || !mounted || _draftJson() != null) return;
      final raw = row.data['value'] as String;
      final draft = jsonDecode(raw) as Map<String, dynamic>;
      String text(String key) => draft[key] is String ? draft[key] as String : '';
      var categoryId = draft['categoryId'] is String ? draft['categoryId'] as String : null;
      if (categoryId != null) {
        final categories = await ref.read(productFormCategoriesProvider.future);
        if (!categories.any((c) => c.isActive && c.id == categoryId)) categoryId = null;
      }
      var imagePath = draft['imagePath'] is String ? draft['imagePath'] as String : null;
      if (imagePath != null && !File(imagePath).existsSync()) imagePath = null;
      if (!mounted || _draftJson() != null) return;
      _writtenDraft = raw;
      setState(() {
        _nameController.text = text('name');
        _retailController.text = text('retail');
        _wholesaleController.text = text('wholesale');
        _costController.text = text('cost');
        _reorderController.text = text('reorder').isEmpty ? '0' : text('reorder');
        _barcodeController.text = text('barcode');
        _initialStockController.text = text('initialStock').isEmpty ? '0' : text('initialStock');
        _openingBatchController.text = text('batch');
        _openingExpiryController.text = text('expiry');
        final purchased = DateTime.tryParse(text('purchaseDate'));
        if (purchased != null && !purchased.isAfter(ref.read(clockProvider).now().toLocal())) _openingPurchaseDate = purchased;
        _categoryId = categoryId;
        _imagePath = imagePath;
        _prescriptionOnly = draft['prescriptionOnly'] == true;
        for (final pack in (draft['packs'] is List ? draft['packs'] as List : const [])) {
          if (pack is! Map || _packs.length >= maxPacksPerProduct) continue;
          final row = _newPack();
          row.name.text = pack['name'] is String ? pack['name'] as String : '';
          row.units.text = pack['units'] is String ? pack['units'] as String : '';
          row.retail.text = pack['retail'] is String ? pack['retail'] as String : '';
          row.wholesale.text = pack['wholesale'] is String ? pack['wholesale'] as String : '';
          _packs.add(row);
        }
        _draftRestored = true;
        _restoreCount++;
      });
    } catch (_) {
      // a draft that cannot be read (from an older version, or damaged) is simply not offered
    }
  }

  /// "Start over": an empty form, and no draft.
  void _discardDraft() {
    final removed = [..._packs];
    setState(() {
      for (final controller in [
        _nameController,
        _retailController,
        _wholesaleController,
        _costController,
        _barcodeController,
        _openingBatchController,
        _openingExpiryController,
      ]) {
        controller.clear();
      }
      _reorderController.text = '0';
      _initialStockController.text = '0';
      _openingPurchaseDate = ref.read(clockProvider).now().toLocal();
      _categoryId = null;
      _imagePath = null;
      _prescriptionOnly = false;
      _packs.clear();
      _draftRestored = false;
      _restoreCount++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final row in removed) {
        row.dispose();
      }
    });
    _queueDraft('');
  }

  /// Chemist features: the retail price fills in the cost and the wholesale price (Settings > Chemist features).
  void _retailTyped(String text) {
    final settings = ref.read(chemistSettingsProvider).value;
    if (settings == null || !settings.fillsPricesIn) return;
    final retail = _parseMoney(text);
    if (retail == null || retail.cents <= 0) return;
    final cost = autoCostPrice(retail, settings.costFactor);
    _costController.text = cost.toMajorDouble.toStringAsFixed(2);
    _wholesaleController.text =
        autoWholesalePrice(cost, settings.wholesaleFactor, retail: retail).toMajorDouble.toStringAsFixed(2);
  }

  /// A cost price typed by hand fills in the wholesale price from it.
  void _costTyped(String text) {
    final settings = ref.read(chemistSettingsProvider).value;
    if (settings == null || !settings.fillsPricesIn) return;
    final cost = _parseMoney(text);
    if (cost == null || cost.cents <= 0) return;
    final retail = _parseMoney(_retailController.text);
    _wholesaleController.text =
        autoWholesalePrice(cost, settings.wholesaleFactor, retail: retail).toMajorDouble.toStringAsFixed(2);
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
    _change(() => _imagePath = destination);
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
            openingPurchaseDate: _openingPurchaseDate,
          );

    result.when(
      ok: (_) {
        if (!_isEdit) {
          _created = true;
          _queueDraft('');
        }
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
                _change(() => _packs.removeAt(index));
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
          onChanged: (value) => _change(() => _prescriptionOnly = value),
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
              onPressed: () => _change(() => _packs.add(_newPack())),
              icon: const Icon(Icons.add),
              label: const Text('Add a pack'),
            ),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(productFormCategoriesProvider);
    final chemistOn = chemistFeaturesOn(ref);
    final fillsPricesIn = ref.watch(chemistSettingsProvider).value?.fillsPricesIn ?? false;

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
              if (_draftRestored)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.restore, size: 18),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('What you typed last time was kept.')),
                      TextButton(
                        key: const Key('product-draft-discard'),
                        onPressed: _discardDraft,
                        child: const Text('Start over'),
                      ),
                    ],
                  ),
                ),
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
                key: const Key('product-name'),
                controller: _nameController,
                decoration: const InputDecoration(labelText: 'Product name'),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter a name' : null,
              ),
              const SizedBox(height: 12),
              categoriesAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text('Failed to load categories: $e'),
                data: (categories) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('product-category-$_restoreCount'),
                        initialValue: categories.any((c) => c.isActive && c.id == _categoryId) ? _categoryId : null,
                        decoration: const InputDecoration(labelText: 'Category'),
                        items: categories
                            .where((c) => c.isActive)
                            .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                            .toList(),
                        onChanged: (id) => _change(() => _categoryId = id),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // a category that is not listed yet is made right here (owner, 2026-12-19)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: IconButton.filledTonal(
                        key: const Key('product-category-new'),
                        tooltip: 'New category',
                        icon: const Icon(Icons.add),
                        onPressed: _submitting ? null : () => _newCategory(categories),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      key: const Key('product-retail'),
                      controller: _retailController,
                      decoration: InputDecoration(
                        labelText: 'Retail price',
                        helperText: fillsPricesIn ? 'Fills in the cost and wholesale prices' : null,
                      ),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: _retailTyped,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      key: const Key('product-wholesale'),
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
                      key: const Key('product-cost'),
                      controller: _costController,
                      decoration: const InputDecoration(labelText: 'Cost price'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: _costTyped,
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
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('opening-purchase-date'),
                  onPressed: _submitting ? null : () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _openingPurchaseDate,
                      firstDate: DateTime(2000),
                      lastDate: ref.read(clockProvider).now().toLocal(),
                    );
                    if (picked == null || !mounted) return;
                    setState(() => _openingPurchaseDate = picked);
                    _draftChanged();
                  },
                  icon: const Icon(Icons.event_outlined),
                  label: Text('Opening stock purchased: ${MaterialLocalizations.of(context).formatMediumDate(_openingPurchaseDate)}'),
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
              if (_isEdit && chemistOn) ...[
                const SizedBox(height: 12),
                ShelfBatchesPanel(productId: widget.existing!.id),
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

/// Asks for a new category's name. Its own state, so the text field lives exactly as long as the dialog (also while it
/// closes).
class _NewCategoryDialog extends StatefulWidget {
  const _NewCategoryDialog();

  @override
  State<_NewCategoryDialog> createState() => _NewCategoryDialogState();
}

class _NewCategoryDialogState extends State<_NewCategoryDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('New category'),
        content: TextField(
          key: const Key('new-category-name'),
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Category name'),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const Key('new-category-save'),
            onPressed: () => Navigator.pop(context, _name.text),
            child: const Text('Add'),
          ),
        ],
      );
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../domain/services/business_settings_service.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/chemist_pricing.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/shop_sections.dart';
import '../../domain/services/shop_settings_gate.dart';
import '../categories/categories_screen.dart' show allCategoriesProvider;

/// Settings > Chemist features (administrators): one switch for the whole shop. On, every till of the shop gets expiry
/// dates and batches on stock received (and the Expiring soon list), prescription-only medicines (checkout asks for the
/// prescription; the Prescription register), and selling a medicine by box, strip or tablet.
class ChemistSettingsScreen extends ConsumerStatefulWidget {
  const ChemistSettingsScreen({super.key});

  @override
  ConsumerState<ChemistSettingsScreen> createState() => _ChemistSettingsScreenState();
}

class _ChemistSettingsScreenState extends ConsumerState<ChemistSettingsScreen> {
  final _days = TextEditingController();
  final _costFactor = TextEditingController();
  final _wholesaleFactor = TextEditingController();
  bool? _enabled;
  bool _autoPrices = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _days.dispose();
    _costFactor.dispose();
    _wholesaleFactor.dispose();
    super.dispose();
  }

  /// What the factors give for a retail price of 100, so the owner sees what they set.
  String _example() {
    final cost = parsePriceFactor(_costFactor.text);
    final wholesale = parsePriceFactor(_wholesaleFactor.text);
    if (cost == null || wholesale == null) return 'Enter both factors as numbers between 0.01 and 10.';
    final costPrice = autoCostPrice(Money.fromMajor(100), cost);
    final wholesalePrice = autoWholesalePrice(costPrice, wholesale);
    return 'Example: retail 100.00 gives cost ${costPrice.toMajorDouble.toStringAsFixed(2)} and wholesale '
        '${wholesalePrice.toMajorDouble.toStringAsFixed(2)}.';
  }

  /// For a shop that had Chemist features on before 2.1.14: the medicine categories it does not have yet.
  Future<void> _addCategories() async {
    setState(() => _saving = true);
    final added =
        await ref.read(categoryServiceProvider).addMissing(commonMedicineCategories, section: ShopSection.pharmacy);
    ref.invalidate(allCategoriesProvider);
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(added == 0
            ? 'The shop already has every one of the usual medicine categories.'
            : '$added medicine ${added == 1 ? 'category was' : 'categories were'} added.'),
      ));
  }

  Future<void> _save() async {
    final days = int.tryParse(_days.text.trim());
    if (days == null) {
      setState(() => _error =
          'Enter a number of days between ${ChemistSettings.minWarningDays} and ${ChemistSettings.maxWarningDays}.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    // the shop's settings are changed on its main device only (the shop server refuses them from any other)
    final refusal = await ref.read(shopSettingsGateProvider).refusal();
    if (!mounted) return;
    if (refusal != null) {
      setState(() {
        _saving = false;
        _error = refusal;
      });
      return;
    }
    final result = await saveChemistSettings(
      ref.read(businessSettingsServiceProvider),
      enabled: _enabled ?? false,
      expiryWarningDays: days,
      autoPrices: _autoPrices,
      costFactor: parsePriceFactor(_costFactor.text),
      wholesaleFactor: parsePriceFactor(_wholesaleFactor.text),
    );
    if (!mounted) return;
    // Include shops that enabled Chemist features before category seeding was added.
    final added = result.isOk && (_enabled ?? false)
        ? await ref.read(categoryServiceProvider).addMissing(commonMedicineCategories, section: ShopSection.pharmacy)
        : 0;
    if (added > 0) ref.invalidate(allCategoriesProvider);
    if (!mounted) return;
    result.when(
      ok: (_) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text((_enabled ?? false)
                ? 'Chemist features are on for this shop.${added > 0 ? ' $added medicine categories were added.' : ''}'
                : 'Chemist features are off.'),
          ),
        );
      },
      failure: (message) => setState(() {
        _saving = false;
        _error = message;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loaded = ref.watch(chemistSettingsProvider);
    final settings = loaded.value;
    if (settings != null && _enabled == null) {
      _enabled = settings.enabled;
      _days.text = '${settings.expiryWarningDays}';
      _autoPrices = settings.autoPrices;
      _costFactor.text = priceFactorLabel(settings.costFactor);
      _wholesaleFactor.text = priceFactorLabel(settings.wholesaleFactor);
    }
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Chemist Features')),
      body: settings == null
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    SwitchListTile(
                      key: const Key('chemist-switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Chemist features'),
                      subtitle: const Text('For a chemist or pharmacy. Applies to every till in this shop.'),
                      value: _enabled ?? false,
                      onChanged: _saving ? null : (value) => setState(() => _enabled = value),
                    ),
                    const SizedBox(height: 8),
                    Text('When on:', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 6),
                    const _Point('Expiry dates and batch numbers when stock is received, and an Expiring soon list '
                        'on the dashboard and in Reports, with a way to write off expired stock.'),
                    const _Point('Prescription-only medicines: the till asks for the patient, the prescriber and the '
                        'prescription number before the sale, and Reports has a Prescription register.'),
                    const _Point('Selling a medicine by box, strip or tablet, each at its own price. Stock is counted '
                        'in single units (tablets).'),
                    const _Point('The NexaPOS Lite till (old iPad) does not show prescription-only medicines and sells '
                        'single units only.'),
                    const _Point('The usual medicine categories (Painkillers, Antibiotics, Antimalarials, Cough & Cold, '
                        'Vitamins & Supplements, Antacids, First Aid, Skin Care, Baby Care) are added when it is turned '
                        'on - each only if the shop does not have it yet.'),
                    if (ref.watch(chemistSettingsProvider).value?.enabled ?? false)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          key: const Key('chemist-add-categories'),
                          onPressed: _saving ? null : _addCategories,
                          icon: const Icon(Icons.category_outlined),
                          label: const Text('Add the usual medicine categories'),
                        ),
                      ),
                    const SizedBox(height: 16),
                    TextField(
                      key: const Key('chemist-warning-days'),
                      controller: _days,
                      enabled: !_saving,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Warn about expiry this many days ahead',
                        helperText: 'Batches that expire within this many days are listed in Expiring soon.',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text('Prices of a new product', style: theme.textTheme.titleSmall),
                    SwitchListTile(
                      key: const Key('chemist-auto-prices'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Fill in the cost and wholesale prices'),
                      subtitle: const Text('Typing the retail price on the product form fills in the cost price '
                          '(retail x cost factor) and the wholesale price (cost x wholesale factor, rounded to the '
                          'nearest 5). Either can still be changed by hand.'),
                      value: _autoPrices,
                      onChanged: _saving ? null : (value) => setState(() => _autoPrices = value),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('chemist-cost-factor'),
                            controller: _costFactor,
                            enabled: !_saving && _autoPrices,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Cost factor',
                              helperText: 'cost = retail x this (0.75)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            key: const Key('chemist-wholesale-factor'),
                            controller: _wholesaleFactor,
                            enabled: !_saving && _autoPrices,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Wholesale factor',
                              helperText: 'wholesale = cost x this (1.111)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_autoPrices) ...[
                      const SizedBox(height: 8),
                      Text(_example(), key: const Key('chemist-pricing-example'), style: theme.textTheme.bodySmall),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      key: const Key('chemist-save'),
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Save'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _Point extends StatelessWidget {
  const _Point(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(padding: EdgeInsets.only(top: 2, right: 8), child: Icon(Icons.check, size: 16)),
            Expanded(child: Text(text)),
          ],
        ),
      );
}

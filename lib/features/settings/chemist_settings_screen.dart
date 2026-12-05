import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/business_settings_service.dart';
import '../../domain/services/chemist_settings.dart';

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
  bool? _enabled;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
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
    final result = await saveChemistSettings(
      ref.read(businessSettingsServiceProvider),
      enabled: _enabled ?? false,
      expiryWarningDays: days,
    );
    if (!mounted) return;
    result.when(
      ok: (_) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text((_enabled ?? false) ? 'Chemist features are on for this shop.' : 'Chemist features are off.')),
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

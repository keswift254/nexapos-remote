import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/services/stock_service.dart' show expiryDateForStorage;

/// An expiry (Chemist features): month and year only, MM-YYYY, as printed on a medicine pack (owner, 2026-12-10) -
/// typed, or picked with [showExpiryMonthPicker]. Empty means none. What the controller holds is as typed - save
/// [expiryDateForStorage] of it (the month's last day).
class ExpiryDateField extends StatelessWidget {
  const ExpiryDateField({super.key, required this.controller, this.enabled = true, this.labelText});

  final TextEditingController controller;
  final bool enabled;
  final String? labelText;

  Future<void> _pick(BuildContext context) async {
    final stored = expiryDateForStorage(controller.text);
    final current = DateTime.tryParse(stored);
    final picked = await showExpiryMonthPicker(context, initial: current);
    if (picked != null) {
      controller.text = '${picked.month.toString().padLeft(2, '0')}-${picked.year}';
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        enabled: enabled,
        keyboardType: TextInputType.datetime,
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9./ -]')), LengthLimitingTextInputFormatter(10)],
        decoration: InputDecoration(
          labelText: labelText ?? 'Expiry (optional)',
          hintText: 'MM-YYYY',
          suffixIcon: IconButton(
            key: const Key('expiry-pick'),
            tooltip: 'Pick the month',
            icon: const Icon(Icons.calendar_month),
            onPressed: enabled ? () => _pick(context) : null,
          ),
        ),
      );
}

const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A month-and-year picker: the year with arrows and the twelve months. It opens on [initial]'s year, or on THIS
/// year (2.1.5's calendar opened a year ahead, so tapping "25" gave next year - owner's report 2026-12-10). Returns
/// the first of the chosen month, or null when closed.
Future<DateTime?> showExpiryMonthPicker(BuildContext context, {DateTime? initial, DateTime? now}) {
  final today = now ?? DateTime.now();
  return showDialog<DateTime>(
    context: context,
    builder: (context) => _ExpiryMonthPicker(
      initialYear: initial?.year ?? today.year,
      selected: initial == null ? null : DateTime(initial.year, initial.month),
      today: DateTime(today.year, today.month),
    ),
  );
}

class _ExpiryMonthPicker extends StatefulWidget {
  const _ExpiryMonthPicker({required this.initialYear, required this.selected, required this.today});

  final int initialYear;
  final DateTime? selected;
  final DateTime today;

  @override
  State<_ExpiryMonthPicker> createState() => _ExpiryMonthPickerState();
}

class _ExpiryMonthPickerState extends State<_ExpiryMonthPicker> {
  late int year = widget.initialYear.clamp(2000, 2200);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Expiry month'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  key: const Key('expiry-year-back'),
                  tooltip: 'Year before',
                  onPressed: year > 2000 ? () => setState(() => year--) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('$year', key: const Key('expiry-year'), style: Theme.of(context).textTheme.titleLarge),
                IconButton(
                  key: const Key('expiry-year-next'),
                  tooltip: 'Next year',
                  onPressed: year < 2200 ? () => setState(() => year++) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            const SizedBox(height: 8),
            GridView.count(
              shrinkWrap: true,
              crossAxisCount: 4,
              childAspectRatio: 1.8,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (var month = 1; month <= 12; month++)
                  Builder(builder: (context) {
                    final date = DateTime(year, month);
                    final chosen = widget.selected == date;
                    final thisMonth = widget.today == date;
                    return chosen
                        ? FilledButton(
                            key: Key('expiry-month-$month'),
                            style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                            onPressed: () => Navigator.of(context).pop(date),
                            child: Text(_monthNames[month - 1]),
                          )
                        : OutlinedButton(
                            key: Key('expiry-month-$month'),
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              side: thisMonth ? BorderSide(color: scheme.primary, width: 2) : null,
                            ),
                            onPressed: () => Navigator.of(context).pop(date),
                            child: Text(_monthNames[month - 1]),
                          );
                  }),
              ],
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel'))],
    );
  }
}

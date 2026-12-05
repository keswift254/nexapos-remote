import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../domain/services/stock_service.dart' show expiryDateForStorage;

/// An expiry date (Chemist features): typed as DD-MM-YYYY, or picked from a calendar. Empty means none. What the
/// controller holds is as typed - save [expiryDateForStorage] of it.
class ExpiryDateField extends StatelessWidget {
  const ExpiryDateField({super.key, required this.controller, this.enabled = true});

  final TextEditingController controller;
  final bool enabled;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final current = DateTime.tryParse(expiryDateForStorage(controller.text));
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime(now.year + 1, now.month, now.day),
      firstDate: DateTime(2000),
      lastDate: DateTime(2200),
      helpText: 'Expiry date',
    );
    if (picked != null) controller.text = DateFormat('dd-MM-yyyy').format(picked);
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        enabled: enabled,
        keyboardType: TextInputType.datetime,
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9./-]')), LengthLimitingTextInputFormatter(10)],
        decoration: InputDecoration(
          labelText: 'Expiry date (optional)',
          hintText: 'DD-MM-YYYY',
          suffixIcon: IconButton(
            tooltip: 'Pick the date',
            icon: const Icon(Icons.calendar_month),
            onPressed: enabled ? () => _pick(context) : null,
          ),
        ),
      );
}

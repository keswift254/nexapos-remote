import 'package:flutter/material.dart';

import '../../domain/entities/prescription.dart';

/// Chemist features: asks for the prescription a sale of a prescription-only medicine ([medicineName]) is made on -
/// the patient, the prescriber and the prescription number, all three needed. Null when the cashier cancels (nothing
/// is sold then). [initial] fills the fields in (the same cart, tried again).
Future<Prescription?> showPrescriptionDialog(
  BuildContext context, {
  required String medicineName,
  Prescription? initial,
}) =>
    showDialog<Prescription>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _PrescriptionDialog(medicineName: medicineName, initial: initial),
    );

class _PrescriptionDialog extends StatefulWidget {
  const _PrescriptionDialog({required this.medicineName, this.initial});

  final String medicineName;
  final Prescription? initial;

  @override
  State<_PrescriptionDialog> createState() => _PrescriptionDialogState();
}

class _PrescriptionDialogState extends State<_PrescriptionDialog> {
  late final _patient = TextEditingController(text: widget.initial?.patientName ?? '');
  late final _prescriber = TextEditingController(text: widget.initial?.prescriberName ?? '');
  late final _number = TextEditingController(text: widget.initial?.prescriptionNumber ?? '');
  String? _error;

  @override
  void dispose() {
    _patient.dispose();
    _prescriber.dispose();
    _number.dispose();
    super.dispose();
  }

  void _continue() {
    final given = Prescription(
      patientName: _patient.text,
      prescriberName: _prescriber.text,
      prescriptionNumber: _number.text,
    );
    final problem = given.problem;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context).pop(given.trimmed());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    InputDecoration field(String label, String? hint) =>
        InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder(), isDense: true);
    return AlertDialog(
      title: const Text('Prescription'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${widget.medicineName} is a prescription-only medicine. '
                  'Enter the prescription it is sold on - it goes in the Prescription register.'),
              const SizedBox(height: 16),
              TextField(
                key: const Key('rx-patient'),
                controller: _patient,
                autofocus: true,
                maxLength: Prescription.maxLength,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: field("Patient's name", null),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('rx-prescriber'),
                controller: _prescriber,
                maxLength: Prescription.maxLength,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: field('Prescriber', 'The doctor or clinic'),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('rx-number'),
                controller: _number,
                maxLength: Prescription.maxLength,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _continue(),
                decoration: field('Prescription number', null),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('rx-continue'), onPressed: _continue, child: const Text('Continue')),
      ],
    );
  }
}

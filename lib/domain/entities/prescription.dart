/// The prescription a sale of a prescription-only medicine is made on (Chemist features, 1.0.100): recorded on the
/// sale (sales.patient_name / prescriber_name / prescription_number) and listed in the Prescription register.
class Prescription {
  final String patientName;
  final String prescriberName;
  final String prescriptionNumber;

  const Prescription({
    required this.patientName,
    required this.prescriberName,
    required this.prescriptionNumber,
  });

  static const maxLength = 100;

  Prescription trimmed() => Prescription(
        patientName: patientName.trim(),
        prescriberName: prescriberName.trim(),
        prescriptionNumber: prescriptionNumber.trim(),
      );

  /// Nothing filled in at all.
  bool get isEmpty =>
      patientName.trim().isEmpty && prescriberName.trim().isEmpty && prescriptionNumber.trim().isEmpty;

  /// What is wrong with it, or null when it can be recorded.
  String? get problem {
    final t = trimmed();
    if (t.patientName.isEmpty || t.prescriberName.isEmpty || t.prescriptionNumber.isEmpty) {
      return "Enter the patient's name, the prescriber and the prescription number.";
    }
    if (t.patientName.length > maxLength ||
        t.prescriberName.length > maxLength ||
        t.prescriptionNumber.length > maxLength) {
      return 'Keep each prescription detail to $maxLength characters or fewer.';
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is Prescription &&
      other.patientName == patientName &&
      other.prescriberName == prescriberName &&
      other.prescriptionNumber == prescriptionNumber;

  @override
  int get hashCode => Object.hash(patientName, prescriberName, prescriptionNumber);
}

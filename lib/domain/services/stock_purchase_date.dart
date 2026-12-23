/// The purchase date is kept in the stock movement's note so older tills and
/// the shop sync server can carry it without a schema change. createdAt remains
/// the audit time when the stock was entered into NexaPOS.
const _purchaseDatePrefix = 'Purchase date: ';

String stockPurchaseDateIso(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

String stockPurchaseNote(DateTime date, String? note) {
  final extra = note?.trim() ?? '';
  final dated = '$_purchaseDatePrefix${stockPurchaseDateIso(date)}';
  return extra.isEmpty ? dated : '$dated\n$extra';
}

/// Purchase details travel in the existing movement note so older devices can
/// still sync the movement without a database migration. A newline in a user
/// field must never be able to impersonate a metadata line.
String stockPurchaseNoteWithDetails(
  DateTime date,
  String? note, {
  String? supplier,
  String? invoice,
  int? unitCostCents,
}) {
  if ((supplier?.trim().isNotEmpty != true) &&
      (invoice?.trim().isNotEmpty != true) &&
      unitCostCents == null) {
    return stockPurchaseNote(date, note);
  }
  String clean(String? value) =>
      (value ?? '').replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  final lines = <String>['$_purchaseDatePrefix${stockPurchaseDateIso(date)}'];
  if (clean(supplier).isNotEmpty) lines.add('Supplier: ${clean(supplier)}');
  if (clean(invoice).isNotEmpty) lines.add('Invoice: ${clean(invoice)}');
  if (unitCostCents != null) lines.add('Unit cost cents: $unitCostCents');
  if (clean(note).isNotEmpty) lines.add('Note: ${clean(note)}');
  return lines.join('\n');
}

({String? supplier, String? invoice, int? unitCostCents})
stockPurchaseDetailsFromNote(String? note) {
  String? value(String prefix) {
    for (final line in (note ?? '').split('\n').skip(1)) {
      if (line.startsWith(prefix)) return line.substring(prefix.length).trim();
    }
    return null;
  }

  final cents = int.tryParse(value('Unit cost cents: ') ?? '');
  return (
    supplier: value('Supplier: '),
    invoice: value('Invoice: '),
    unitCostCents: cents,
  );
}

String? stockPurchaseDateFromNote(String? note) {
  if (note == null || !note.startsWith(_purchaseDatePrefix)) return null;
  final firstLine = note.split('\n').first;
  final value = firstLine.substring(_purchaseDatePrefix.length);
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return null;
  final year = int.parse(value.substring(0, 4));
  final month = int.parse(value.substring(5, 7));
  final day = int.parse(value.substring(8, 10));
  final date = DateTime(year, month, day);
  return date.year == year && date.month == month && date.day == day
      ? value
      : null;
}

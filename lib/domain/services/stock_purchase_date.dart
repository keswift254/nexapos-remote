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

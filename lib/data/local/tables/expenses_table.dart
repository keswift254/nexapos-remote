import 'package:drift/drift.dart';
import 'synced_columns.dart';
import 'users_table.dart';

/// Soft-delete replaces PHP's hard `DELETE FROM expenses`.
class Expenses extends Table with SyncedColumns {
  TextColumn get userId => text().nullable().references(Users, #id)();
  TextColumn get expenseDate => text()();
  TextColumn get title => text()();
  IntColumn get amountCents => integer()();
  TextColumn get note => text().nullable()();

  /// 2.1.16, Shop sections: the part of the shop the expense is for - 'pharmacy', 'cosmetics', 'general', or 'shop' for
  /// the whole shop (null = the whole shop too: an expense made before the feature or on an older till).
  TextColumn get section => text().nullable()();
}

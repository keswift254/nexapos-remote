import 'package:drift/drift.dart';
import 'synced_columns.dart';

/// Status values: 'active', 'disabled' (mirrors PHP's categories.status).
class Categories extends Table with SyncedColumns {
  TextColumn get name => text()();
  TextColumn get status => text().withDefault(const Constant('active'))();

  /// 2.1.16, Shop sections (Settings > Shop sections): the part of the shop this category belongs to - 'pharmacy',
  /// 'cosmetics' or 'general' (see shop_sections.dart). Null = not chosen yet, reported under General store. Synced like
  /// the Chemist fields (chemistPayloadKeys): an older till does not know it.
  TextColumn get section => text().nullable()();
}

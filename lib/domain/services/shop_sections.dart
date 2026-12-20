import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';

/// Shop sections (2.1.16, owner 2026-12-21): a shop that sells medicines, cosmetics and other goods puts each category in
/// one of three sections and sees the Reports for one section at a time (Pharmacy also by its categories). Off for every
/// shop until an administrator turns it on in Settings > Shop sections.
enum ShopSection {
  pharmacy('pharmacy', 'Pharmacy'),
  cosmetics('cosmetics', 'Cosmetics'),
  general('general', 'General store');

  const ShopSection(this.code, this.label);

  /// As stored and synced.
  final String code;
  final String label;

  /// The section stored as [code]; a category with none (or one this version does not know) is General store.
  static ShopSection of(String? code) {
    for (final section in values) {
      if (section.code == code) return section;
    }
    return general;
  }
}

/// An expense that is for the whole shop, not one section (stored like this once chosen, so the choice syncs).
const wholeShopExpense = 'shop';

/// The codes a category can carry.
final categorySectionCodes = {for (final s in ShopSection.values) s.code};

/// The codes an expense can carry: a section, or the whole shop.
final expenseSectionCodes = {...categorySectionCodes, wholeShopExpense};

/// What an expense's section reads as: the section's name, or "Whole shop".
String expenseSectionLabel(String? code) =>
    categorySectionCodes.contains(code) ? ShopSection.of(code).label : 'Whole shop';

/// The shop's switch, live: it follows the business settings row (a switch turned on at another till shows here as soon
/// as sync brings it). Anything that cannot be read is "off". Read like chemistSettingsProvider, for the same reason.
final shopSectionsOnProvider = StreamProvider<bool>((ref) async* {
  final db = ref.watch(appDatabaseProvider);
  Future<bool> read() async {
    final row = await (db.select(db.businessSettings)..limit(1)).getSingleOrNull();
    return row?.categorySections ?? false;
  }

  var last = await read();
  yield last;
  await for (final _ in db.tableUpdates(TableUpdateQuery.onTable(db.businessSettings))) {
    final now = await read();
    if (now == last) continue;
    yield last = now;
  }
});

/// Whether Shop sections are on, for a widget (false until the setting has loaded, and on any error).
bool shopSectionsOn(WidgetRef ref) => ref.watch(shopSectionsOnProvider).value ?? false;

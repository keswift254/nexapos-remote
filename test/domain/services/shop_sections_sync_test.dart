import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/sync/sync_table_registry.dart';
import 'package:nexapos_mobile/domain/entities/expense.dart';

import '../../support/fake_shop_cloud.dart';
import '../../support/shop_harness.dart' show HarnessClock;
import '../../support/sync_device.dart';

/// Shop sections (2.1.16): the switch, a category's section and an expense's travel between the tills like the Chemist
/// fields - a till running an older version never wipes them, and one that ran an older version fills them in once.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late HarnessClock clock;
  late FakeShopCloud cloud;

  setUp(() {
    clock = HarnessClock(DateTime.utc(2027, 1, 15, 9));
    cloud = FakeShopCloud(now: clock.now);
  });

  Future<String?> sectionOf(SyncDevice till, String table, String id) async =>
      (await till.db.customSelect('SELECT section FROM "$table" WHERE id = ?', variables: [Variable.withString(id)])
              .getSingle())
          .readNullable<String>('section');

  Future<String> expense(SyncDevice till, String title, String? section) async {
    final id = 'exp-$title';
    await till.expenses.create(Expense(
      id: id,
      expenseDate: DateTime(2027, 1, 15),
      title: title,
      amount: const Money(1000),
      createdAt: clock.now(),
      section: section,
    ));
    return id;
  }

  Future<void> turnOn(SyncDevice till) =>
      BusinessSettingsRepositoryImpl(till.db, till.db.businessSettingsDao, till.meta, clock).updateCategorySections(enabled: true);

  Future<bool?> switchOn(SyncDevice till) async =>
      (await till.db.select(till.db.businessSettings).getSingle()).categorySections;

  group('on one till', () {
    late SyncDevice till;
    setUp(() async {
      till = await SyncDevice.create('PC', cloud, clock);
      await till.openShop();
    });
    tearDown(() => till.db.close());

    Map<String, dynamic> fromOlderTill(String table, Map<String, dynamic> json) =>
        {...json}..removeWhere((key, _) => chemistPayloadKeys[table]!.contains(key));

    Future<Map<String, dynamic>> sent(String table, String id) async =>
        (await syncTableAdapters[table]!.pendingRowsJson(till.db, till.id, 0)).lastWhere((row) => row['id'] == id);

    test('an older till renaming a category keeps its section; a payload with one changes it', () async {
      final id = await till.addCategory('Antibiotics');
      final category = (await till.categories.findById(id))!;
      await till.categories.update(category.copyWith(section: 'pharmacy'));
      final row = await (till.db.select(till.db.categories)..where((c) => c.id.equals(id))).getSingle();

      await syncTableAdapters['categories']!
          .applyPayload(till.db, fromOlderTill('categories', row.toJson())..['name'] = 'Antibiotic drugs');
      expect((await till.categories.findById(id))!.name, 'Antibiotic drugs');
      expect(await sectionOf(till, 'categories', id), 'pharmacy');

      await syncTableAdapters['categories']!.applyPayload(till.db, row.toJson()..['section'] = 'cosmetics');
      expect(await sectionOf(till, 'categories', id), 'cosmetics');
    });

    test('an older till deleting an expense keeps its section', () async {
      final id = await expense(till, 'Pharmacist', 'pharmacy');
      final row = await (till.db.select(till.db.expenses)..where((e) => e.id.equals(id))).getSingle();
      await syncTableAdapters['expenses']!
          .applyPayload(till.db, fromOlderTill('expenses', row.toJson())..['deletedAt'] = clock.now().toIso8601String());
      expect(await sectionOf(till, 'expenses', id), 'pharmacy');
    });

    test('an older till saving the business details keeps the switch on', () async {
      await turnOn(till);
      final row = await till.db.select(till.db.businessSettings).getSingle();
      await syncTableAdapters['business_settings']!
          .applyPayload(till.db, fromOlderTill('business_settings', row.toJson())..['businessName'] = 'Afya');
      expect(await switchOn(till), isTrue);
    });

    test('what a till sends: no section is left out, a section is sent', () async {
      final none = await till.addCategory('Bread');
      expect((await sent('categories', none)).containsKey('section'), isFalse,
          reason: 'not known - an older server and older tills see the record exactly as before');
      final pharmacy = await till.addCategory('Painkillers');
      await till.categories.update((await till.categories.findById(pharmacy))!.copyWith(section: 'pharmacy'));
      expect((await sent('categories', pharmacy))['section'], 'pharmacy');

      expect((await sent('expenses', await expense(till, 'Old', null))).containsKey('section'), isFalse);
      expect((await sent('expenses', await expense(till, 'Rent', 'shop')))['section'], 'shop');
    });

    test('saving a category without a section never takes its section away', () async {
      final id = await till.addCategory('Antibiotics');
      await till.categories.update((await till.categories.findById(id))!.copyWith(section: 'pharmacy'));
      await till.categories.update((await till.categories.findById(id))!.copyWith(name: 'Anti', section: null));
      expect(await sectionOf(till, 'categories', id), 'pharmacy');
    });
  });

  test('two up-to-date tills share the switch, the sections and the expenses\' sections', () async {
    final first = await SyncDevice.create('PC', cloud, clock);
    await first.openShop();
    final category = await first.addCategory('Lipsticks');
    await first.syncWithCloud();
    final second = await SyncDevice.create('Laptop', cloud, clock);
    await second.join();

    clock.value = clock.value.add(const Duration(minutes: 1));
    await turnOn(first);
    await first.categories.update((await first.categories.findById(category))!.copyWith(section: 'cosmetics'));
    final spent = await expense(first, 'Mirror', 'cosmetics');
    await first.syncWithCloud();
    await second.syncWithCloud();

    expect(await switchOn(second), isTrue);
    expect(await sectionOf(second, 'categories', category), 'cosmetics');
    expect(await sectionOf(second, 'expenses', spent), 'cosmetics');
    await first.db.close();
    await second.db.close();
  });

  group('a till that ran an older version while others used Shop sections', () {
    late SyncDevice first;
    late SyncDevice late_;
    late String category;
    late String spent;

    setUp(() async {
      first = await SyncDevice.create('PC', cloud, clock);
      await first.openShop();
      category = await first.addCategory('Antibiotics');
      await first.syncWithCloud();
      late_ = await SyncDevice.create('Laptop', cloud, clock);
      await late_.join();

      clock.value = clock.value.add(const Duration(minutes: 5));
      await turnOn(first);
      await first.categories.update((await first.categories.findById(category))!.copyWith(section: 'pharmacy'));
      spent = await expense(first, 'Pharmacist', 'pharmacy');
      await first.syncWithCloud();
      await late_.syncWithCloud();
      // What an older version did with it: dropped the fields it did not know. It had asked once already for the
      // Chemist fields and the 2.1.5 ones.
      await late_.db.applyingShopChanges(() => late_.db.keepingUpdatedAt(() async {
            await late_.db.customStatement('UPDATE categories SET section = NULL');
            await late_.db.customStatement('UPDATE expenses SET section = NULL');
            await late_.db.customStatement('UPDATE business_settings SET category_sections = NULL');
          }));
      await late_.db.customStatement("DELETE FROM local_safety_state WHERE id = 'section_fields_filled_2_1_16'");
      for (final flag in ['chemist_fields_filled', 'business_fields_filled_2_1_5']) {
        await late_.db.customStatement("INSERT OR REPLACE INTO local_safety_state(id, value) VALUES('$flag', '1')");
      }
      clock.value = clock.value.add(const Duration(minutes: 5));
    });
    tearDown(() async {
      await first.db.close();
      await late_.db.close();
    });

    test('once updated it fills them in, once, without sending anything back', () async {
      await late_.syncWithCloud();
      expect(await switchOn(late_), isTrue);
      expect(await sectionOf(late_, 'categories', category), 'pharmacy');
      expect(await sectionOf(late_, 'expenses', spent), 'pharmacy');
      expect(await late_.waiting(), 0, reason: 'filling in is not an edit of its own');
    });

    test('a rename on it keeps the section in the shop and on the other till', () async {
      await late_.categories.update((await late_.categories.findById(category))!.copyWith(name: 'Antibiotic drugs'));
      await late_.sync.pushLocalChanges(syncDeviceBaseUrl, 'device-key');
      final held = cloud.latest('categories', category)!;
      expect(held['name'], 'Antibiotic drugs');
      expect(held['section'], 'pharmacy', reason: 'the shop carries it forward from the version before');
      await first.syncWithCloud();
      expect((await first.categories.findById(category))!.name, 'Antibiotic drugs');
      expect(await sectionOf(first, 'categories', category), 'pharmacy');
    });
  });

  test('a section value that is not one is not filled in; "shop" only for an expense', () async {
    final till = await SyncDevice.create('PC', cloud, clock);
    await till.openShop();
    final category = await till.addCategory('Bread');
    final spent = await expense(till, 'Rent', null);
    await till.sync.fillInChemistFields('categories', [
      {'id': category, 'section': 'shop'},
    ]);
    expect(await sectionOf(till, 'categories', category), isNull);
    await till.sync.fillInChemistFields('categories', [
      {'id': category, 'section': 'bakery'},
    ]);
    expect(await sectionOf(till, 'categories', category), isNull);
    await till.sync.fillInChemistFields('expenses', [
      {'id': spent, 'section': 'shop'},
    ]);
    expect(await sectionOf(till, 'expenses', spent), 'shop');
    await till.sync.fillInChemistFields('categories', [
      {'id': category, 'section': 'general'},
    ]);
    expect(await sectionOf(till, 'categories', category), 'general');
    await till.db.close();
  });
}

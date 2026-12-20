import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/expense.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../support/fake_shop_cloud.dart';
import '../../support/shop_harness.dart' show HarnessClock;
import '../../support/sync_device.dart';

/// An app update must never change a shop's records: not what they say, not when they were changed, not their change
/// number or device. A device's changes are matched against the copies the shop server already holds and that other
/// devices hold, so an update that rewrote rows (a backfill, a cleanup, a trigger firing during an upgrade) would make
/// every device that installs it disagree with the server - the "already recorded with different content" that once
/// stopped a shop PC's uploads for 27 days. A new upgrade step that touches existing rows fails here.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const syncedTables = [
    'roles',
    'users',
    'categories',
    'products',
    'sales',
    'sale_items',
    'expenses',
    'stock_movements',
    'payment_records',
    'business_settings',
  ];

  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nexapos_upgrade_rows');
    file = File('${dir.path}${Platform.pathSeparator}shop.db');
    final clock = HarnessClock(DateTime.now().toUtc().subtract(const Duration(days: 30)));
    final device = await SyncDevice.create('PC', FakeShopCloud(), clock, open: () => NativeDatabase(file));
    await device.openShop();
    final drinks = await device.addCategory('Drinks');
    final soda = await device.addProduct('Soda', drinks, 6000, 40);
    await device.addProduct('Juice', drinks, 9000, 12);
    clock.value = clock.value.add(const Duration(days: 1));
    await device.sell(soda, 2);
    await device.setPrice(soda, 6500);
    await device.expenses.create(Expense(
      id: '',
      expenseDate: clock.value,
      title: 'Transport',
      amount: const Money(30000),
      createdAt: clock.value,
    ));
    await device.db.close();
  });
  tearDown(() => dir.delete(recursive: true));

  Map<String, List<Map<String, Object?>>> read() {
    final db = raw.sqlite3.open(file.path);
    try {
      return {
        for (final table in syncedTables)
          table: [for (final row in db.select('SELECT * FROM "$table" ORDER BY id')) {...row}],
        'device_meta': [for (final row in db.select('SELECT next_local_rev, device_id FROM device_meta')) {...row}],
      };
    } finally {
      db.close();
    }
  }

  Future<void> open() async {
    final db = await SyncDevice.create('PC', FakeShopCloud(), HarnessClock(DateTime.now().toUtc()),
        open: () => NativeDatabase(file));
    await db.db.customSelect('SELECT 1').get();
    await db.db.close();
  }

  test('every upgrade step, from the first database version on, leaves every record exactly as it was', () async {
    final before = read();
    expect(before['sales'], hasLength(1));
    expect(before['products'], hasLength(2));

    // As a database last opened by the very first version: every upgrade step runs on the next open.
    final db = raw.sqlite3.open(file.path);
    db.execute('PRAGMA user_version = 1');
    db.close();
    await open();

    final after = read();
    for (final table in before.keys) {
      expect(after[table], before[table], reason: 'the update changed $table');
    }
  });

  test('a database from before Chemist features (1.0.99) gains their columns, empty, and nothing else changes',
      () async {
    const chemistColumns = {
      'products': ['prescription_only', 'packs'],
      'stock_movements': ['batch_number', 'expiry_date'],
      'sales': ['patient_name', 'prescriber_name', 'prescription_number'],
      'sale_items': ['pack_name', 'pack_units'],
      'business_settings': ['chemist_features', 'expiry_warning_days'],
    };
    final before = read();
    // As 1.0.99 left it: schema 6, none of the chemist columns.
    final db = raw.sqlite3.open(file.path);
    for (final entry in chemistColumns.entries) {
      for (final column in entry.value) {
        db.execute('ALTER TABLE "${entry.key}" DROP COLUMN "$column"');
      }
    }
    db.execute('PRAGMA user_version = 6');
    db.close();

    await open();

    // Every record exactly as 1.0.99 had it (the chemist columns aside: 1.0.99 had none).
    List<Map<String, Object?>>? withoutChemist(String table, List<Map<String, Object?>>? rows) => rows == null
        ? null
        : [
            for (final row in rows)
              {...row}..removeWhere((column, _) => chemistColumns[table]?.contains(column) ?? false),
          ];
    final after = read();
    for (final table in before.keys) {
      expect(withoutChemist(table, after[table]), withoutChemist(table, before[table]),
          reason: 'the update changed $table');
    }
    final check = raw.sqlite3.open(file.path);
    try {
      expect(check.select('PRAGMA user_version').single.values.single, 10);
      for (final entry in chemistColumns.entries) {
        final columns = {for (final row in check.select('PRAGMA table_info("${entry.key}")')) row['name']};
        expect(columns, containsAll(entry.value), reason: entry.key);
        for (final column in entry.value) {
          expect(check.select('SELECT COUNT(*) AS n FROM "${entry.key}" WHERE "$column" IS NOT NULL').single['n'], 0,
              reason: '${entry.key}.$column');
        }
      }
    } finally {
      check.close();
    }
  });

  test('a database from 1.0.100 gains a price type on its sale lines, empty, and nothing else changes', () async {
    final before = read();
    expect(before['sale_items']!.single['price_type'], 'retail', reason: 'this version records it on every sale line');
    // As 1.0.100 left it: schema 7, no price_type on sale lines.
    final db = raw.sqlite3.open(file.path);
    db.execute('ALTER TABLE "sale_items" DROP COLUMN "price_type"');
    db.execute('PRAGMA user_version = 7');
    db.close();

    await open();

    List<Map<String, Object?>>? withoutPriceType(String table, List<Map<String, Object?>>? rows) => rows == null
        ? null
        : [for (final row in rows) {...row}..remove(table == 'sale_items' ? 'price_type' : '')];
    final after = read();
    for (final table in before.keys) {
      expect(withoutPriceType(table, after[table]), withoutPriceType(table, before[table]),
          reason: 'the update changed $table');
    }
    expect(after['sale_items']!.single.containsKey('price_type'), isTrue);
    expect(after['sale_items']!.single['price_type'], isNull, reason: 'an existing line is not given one');
    final check = raw.sqlite3.open(file.path);
    try {
      expect(check.select('PRAGMA user_version').single.values.single, 10);
    } finally {
      check.close();
    }
  });

  test('a database from 2.1.4 gains the receipt details and Chemist pricing, empty, and nothing else changes', () async {
    const added = [
      'po_box',
      'email',
      'receipt_payment_type',
      'receipt_payment_number',
      'receipt_payment_account',
      'auto_prices',
      'cost_factor',
      'wholesale_factor',
    ];
    final before = read();
    // As 2.1.4 left it: schema 8, none of the business settings columns 2.1.5 added.
    final db = raw.sqlite3.open(file.path);
    for (final column in added) {
      db.execute('ALTER TABLE "business_settings" DROP COLUMN "$column"');
    }
    db.execute('PRAGMA user_version = 8');
    db.close();

    await open();

    List<Map<String, Object?>>? withoutAdded(String table, List<Map<String, Object?>>? rows) => rows == null
        ? null
        : [
            for (final row in rows)
              {...row}..removeWhere((column, _) => table == 'business_settings' && added.contains(column)),
          ];
    final after = read();
    for (final table in before.keys) {
      expect(withoutAdded(table, after[table]), withoutAdded(table, before[table]), reason: 'the update changed $table');
    }
    for (final column in added) {
      expect(after['business_settings']!.single.containsKey(column), isTrue, reason: column);
      expect(after['business_settings']!.single[column], isNull, reason: '$column: nothing is filled in');
    }
    final check = raw.sqlite3.open(file.path);
    try {
      expect(check.select('PRAGMA user_version').single.values.single, 10);
    } finally {
      check.close();
    }
  });

  test('a database from 2.1.15 gains Shop sections, empty, and nothing else changes', () async {
    const added = {
      'categories': ['section'],
      'expenses': ['section'],
      'business_settings': ['category_sections'],
    };
    final before = read();
    // As 2.1.15 left it: schema 9, no sections anywhere.
    final db = raw.sqlite3.open(file.path);
    for (final entry in added.entries) {
      for (final column in entry.value) {
        db.execute('ALTER TABLE "${entry.key}" DROP COLUMN "$column"');
      }
    }
    db.execute('PRAGMA user_version = 9');
    db.close();

    await open();

    List<Map<String, Object?>>? withoutAdded(String table, List<Map<String, Object?>>? rows) => rows == null
        ? null
        : [
            for (final row in rows) {...row}..removeWhere((column, _) => added[table]?.contains(column) ?? false),
          ];
    final after = read();
    for (final table in before.keys) {
      expect(withoutAdded(table, after[table]), withoutAdded(table, before[table]), reason: 'the update changed $table');
    }
    for (final entry in added.entries) {
      expect(after[entry.key], isNotEmpty, reason: '${entry.key} has a record to check');
      for (final row in after[entry.key]!) {
        for (final column in entry.value) {
          expect(row.containsKey(column), isTrue, reason: '${entry.key}.$column');
          expect(row[column], isNull, reason: '${entry.key}.$column: nothing is filled in');
        }
      }
    }
    final check = raw.sqlite3.open(file.path);
    try {
      expect(check.select('PRAGMA user_version').single.values.single, 10);
    } finally {
      check.close();
    }
  });

  test('opening the app again (a restart, an update of the same version) leaves every record as it was', () async {
    final before = read();
    await open();
    await open();
    expect(read(), before);
  });
}

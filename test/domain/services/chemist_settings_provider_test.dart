import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/domain/services/chemist_settings.dart';

import '../../support/shop_harness.dart' show HarnessClock;

/// The Chemist features switch every screen reads: live (a switch turned on at another till shows as soon as sync
/// writes the business settings row), and quiet when the row is written without the switch changing.
void main() {
  test('off at first; follows the business settings row as it changes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [appDatabaseProvider.overrideWithValue(db)]);
    final seen = <ChemistSettings>[];
    final subscription = container.listen(chemistSettingsProvider, (_, next) {
      final value = next.value;
      if (value != null) seen.add(value);
    });
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await db.close();
    });

    expect(await container.read(chemistSettingsProvider.future), ChemistSettings.off);

    final settings = BusinessSettingsRepositoryImpl(
        db, db.businessSettingsDao, SyncMetadataService(db), HarnessClock(DateTime.utc(2026, 12, 5, 9)));
    await settings.updateChemistFeatures(enabled: true, expiryWarningDays: 60);
    await pumpEventQueue();
    expect(container.read(chemistSettingsProvider).value, const ChemistSettings(enabled: true, expiryWarningDays: 60));

    // the row written for something else (as a sync of the shop's name would): no new value, so no screen rebuilds
    final before = seen.length;
    await db.customUpdate('UPDATE business_settings SET updated_at = updated_at', updates: {db.businessSettings});
    await pumpEventQueue();
    expect(seen, hasLength(before));

    await settings.updateChemistFeatures(enabled: false, expiryWarningDays: 60);
    await pumpEventQueue();
    expect(container.read(chemistSettingsProvider).value, const ChemistSettings(enabled: false, expiryWarningDays: 60));
  });
}

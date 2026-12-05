import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/result.dart';
import '../entities/business_settings.dart';
import 'business_settings_service.dart';

/// Settings > Chemist features (1.0.100): expiry dates and batches, prescription-only medicines and packs, for the
/// whole shop. Off for every shop until an administrator turns it on.
class ChemistSettings {
  final bool enabled;
  final int expiryWarningDays;

  const ChemistSettings({required this.enabled, required this.expiryWarningDays});

  static const off = ChemistSettings(enabled: false, expiryWarningDays: BusinessSettings.defaultExpiryWarningDays);

  static const minWarningDays = 7;
  static const maxWarningDays = 365;

  @override
  bool operator ==(Object other) =>
      other is ChemistSettings && other.enabled == enabled && other.expiryWarningDays == expiryWarningDays;

  @override
  int get hashCode => Object.hash(enabled, expiryWarningDays);
}

/// The shop's switch, live: it follows the business settings row, so a switch turned on at another till shows here as
/// soon as sync brings it. Anything that cannot be read is "off" - a shop never gets chemist screens by accident.
///
/// It reads the row again on each change to the business settings table, rather than using a drift watch query: those
/// keep their cache on a timer after the last listener goes, and a database cannot then be closed inside a widget
/// test's fake time (the dashboard's change ticker listens the same way).
final chemistSettingsProvider = StreamProvider<ChemistSettings>((ref) async* {
  final db = ref.watch(appDatabaseProvider);
  Future<ChemistSettings> read() async {
    final row = await (db.select(db.businessSettings)..limit(1)).getSingleOrNull();
    return row == null
        ? ChemistSettings.off
        : ChemistSettings(
            enabled: row.chemistFeatures ?? false,
            expiryWarningDays: row.expiryWarningDays ?? BusinessSettings.defaultExpiryWarningDays,
          );
  }

  var last = await read();
  yield last;
  await for (final _ in db.tableUpdates(TableUpdateQuery.onTable(db.businessSettings))) {
    final now = await read();
    if (now == last) continue;
    yield last = now;
  }
});

/// Whether Chemist features are on, for a widget (false until the setting has loaded, and on any error).
bool chemistFeaturesOn(WidgetRef ref) => ref.watch(chemistSettingsProvider).value?.enabled ?? false;

/// Saves the switch (administrators only - the screen is behind the admin route guard).
Future<Result<void>> saveChemistSettings(
  BusinessSettingsService service, {
  required bool enabled,
  required int expiryWarningDays,
}) async {
  if (expiryWarningDays < ChemistSettings.minWarningDays || expiryWarningDays > ChemistSettings.maxWarningDays) {
    return const Result.failure(
      'Choose between ${ChemistSettings.minWarningDays} and ${ChemistSettings.maxWarningDays} days.',
    );
  }
  await service.updateChemistFeatures(enabled: enabled, expiryWarningDays: expiryWarningDays);
  return const Result.ok(null);
}

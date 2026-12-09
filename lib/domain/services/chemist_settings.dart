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

  /// 2.1.5: the product form fills the cost and wholesale prices in from the retail price (see chemist_pricing.dart).
  final bool autoPrices;
  final int costFactor;
  final int wholesaleFactor;

  const ChemistSettings({
    required this.enabled,
    required this.expiryWarningDays,
    this.autoPrices = true,
    this.costFactor = BusinessSettings.defaultCostFactor,
    this.wholesaleFactor = BusinessSettings.defaultWholesaleFactor,
  });

  static const off = ChemistSettings(enabled: false, expiryWarningDays: BusinessSettings.defaultExpiryWarningDays);

  /// Whether the product form fills the prices in: Chemist features on, and the shop has not turned it off.
  bool get fillsPricesIn => enabled && autoPrices;

  static const minWarningDays = 7;
  static const maxWarningDays = 365;

  @override
  bool operator ==(Object other) =>
      other is ChemistSettings &&
      other.enabled == enabled &&
      other.expiryWarningDays == expiryWarningDays &&
      other.autoPrices == autoPrices &&
      other.costFactor == costFactor &&
      other.wholesaleFactor == wholesaleFactor;

  @override
  int get hashCode => Object.hash(enabled, expiryWarningDays, autoPrices, costFactor, wholesaleFactor);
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
            autoPrices: row.autoPrices ?? true,
            costFactor: row.costFactor ?? BusinessSettings.defaultCostFactor,
            wholesaleFactor: row.wholesaleFactor ?? BusinessSettings.defaultWholesaleFactor,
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

/// Saves the switch (administrators only - the screen is behind the admin route guard), and - when given - the pricing:
/// whether the product form fills the cost and wholesale prices in, and the factors (in ten-thousandths, see
/// chemist_pricing.dart; null when the owner's text was not a number in range).
Future<Result<void>> saveChemistSettings(
  BusinessSettingsService service, {
  required bool enabled,
  required int expiryWarningDays,
  bool? autoPrices,
  int? costFactor,
  int? wholesaleFactor,
}) async {
  if (expiryWarningDays < ChemistSettings.minWarningDays || expiryWarningDays > ChemistSettings.maxWarningDays) {
    return const Result.failure(
      'Choose between ${ChemistSettings.minWarningDays} and ${ChemistSettings.maxWarningDays} days.',
    );
  }
  final savesPricing = autoPrices != null;
  if (savesPricing) {
    if (costFactor == null) return const Result.failure('Enter the cost factor as a number between 0.01 and 10 (like 0.75).');
    if (wholesaleFactor == null) {
      return const Result.failure('Enter the wholesale factor as a number between 0.01 and 10 (like 1.111).');
    }
  }
  await service.updateChemistFeatures(enabled: enabled, expiryWarningDays: expiryWarningDays);
  if (savesPricing) {
    await service.updateChemistPricing(autoPrices: autoPrices, costFactor: costFactor!, wholesaleFactor: wholesaleFactor!);
  }
  return const Result.ok(null);
}

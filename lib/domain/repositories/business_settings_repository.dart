import '../entities/business_settings.dart';

/// Single-row settings - unlike every other repository in this app,
/// there's no id to look up by: get()/update() always mean "the one
/// business_settings row", seeded once at database creation time.
abstract class BusinessSettingsRepository {
  Future<BusinessSettings> get();

  /// Saves the business details - never the Chemist features switch (see [updateChemistFeatures]).
  Future<void> update(BusinessSettings settings);

  /// Settings > Chemist features: the shop-wide switch and how far ahead "Expiring soon" looks.
  Future<void> updateChemistFeatures({required bool enabled, required int expiryWarningDays});

  /// Settings > Chemist features: whether the product form fills the cost and wholesale prices in, and the factors.
  Future<void> updateChemistPricing({required bool autoPrices, required int costFactor, required int wholesaleFactor});

  /// 2.1.16, Settings > Shop sections: the shop-wide switch.
  Future<void> updateCategorySections({required bool enabled});
}

import 'package:freezed_annotation/freezed_annotation.dart';

part 'business_settings.freezed.dart';

@freezed
abstract class BusinessSettings with _$BusinessSettings {
  const factory BusinessSettings({
    required String businessName,
    String? address,
    String? phone,
    String? receiptFooter,
    required String currency,
    required int paperWidthMm,
    // Chemist features (Settings > Chemist features): expiry dates and batches, prescription-only medicines, packs.
    // Shop-wide; off for every shop until an administrator turns it on.
    @Default(false) bool chemistFeatures,
    // How far ahead the "Expiring soon" list looks.
    @Default(BusinessSettings.defaultExpiryWarningDays) int expiryWarningDays,
  }) = _BusinessSettings;

  static const defaultExpiryWarningDays = 90;

  const BusinessSettings._();
}

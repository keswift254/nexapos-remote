import 'package:freezed_annotation/freezed_annotation.dart';

part 'business_settings.freezed.dart';

/// The kinds of payment details a receipt can show: a Paybill number with an account number, a Buy Goods till number,
/// or a Pochi la Biashara phone number.
const receiptPaymentTypes = {'paybill', 'buy_goods', 'pochi'};

/// Chemist pricing factors are stored in ten-thousandths: 7500 = 0.75. Any factor must lie between these (0.01 and 10).
const minPriceFactor = 100;
const maxPriceFactor = 100000;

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
    // 2.1.5: on the receipt - the P.O. Box, the shop's email, and where a customer can pay (null = none).
    String? poBox,
    String? email,
    // one of [receiptPaymentTypes], with its number (and the account number for a Paybill)
    String? receiptPaymentType,
    String? receiptPaymentNumber,
    String? receiptPaymentAccount,
    // Chemist features: the product form fills the cost and wholesale prices in from the retail price.
    @Default(true) bool autoPrices,
    @Default(BusinessSettings.defaultCostFactor) int costFactor,
    @Default(BusinessSettings.defaultWholesaleFactor) int wholesaleFactor,
  }) = _BusinessSettings;

  static const defaultExpiryWarningDays = 90;

  /// cost = retail x 0.75
  static const defaultCostFactor = 7500;

  /// wholesale = cost x 1.111, rounded to the nearest 5
  static const defaultWholesaleFactor = 11110;

  const BusinessSettings._();

  /// The receipt's P.O. Box line ("P.O. Box 123-00100 Nairobi"), or null. What the shop typed is shown as it is when it
  /// already says "P.O. Box" (or "Box").
  String? get poBoxLine {
    final box = poBox?.trim();
    if (box == null || box.isEmpty) return null;
    return RegExp(r'^(p\.?\s*o\.?\s*)?box\b', caseSensitive: false).hasMatch(box) ? box : 'P.O. Box $box';
  }

  /// The receipt's phone line: "Tel: 0712 345678" (owner, 2026-12-07), or null.
  String? get phoneLine {
    final number = phone?.trim();
    if (number == null || number.isEmpty) return null;
    return RegExp(r'^tel\b', caseSensitive: false).hasMatch(number) ? number : 'Tel: $number';
  }

  /// The receipt's email line, or null.
  String? get emailLine {
    final address = email?.trim();
    return address == null || address.isEmpty ? null : 'Email: $address';
  }

  /// The business details printed under the name, in order: address, P.O. Box, Tel, Email.
  List<String> get receiptHeaderLines => [
        if ((address ?? '').trim().isNotEmpty) address!.trim(),
        ?poBoxLine,
        ?phoneLine,
        ?emailLine,
      ];

  /// The payment details line for the receipt ("Paybill: 123456  Acc: 0011"), or null when the shop set none.
  String? get receiptPaymentLine {
    final number = receiptPaymentNumber;
    if (number == null || number.isEmpty) return null;
    switch (receiptPaymentType) {
      case 'paybill':
        final account = receiptPaymentAccount;
        return account == null || account.isEmpty ? 'Paybill: $number' : 'Paybill: $number  Acc: $account';
      case 'buy_goods':
        return 'Buy Goods Till: $number';
      case 'pochi':
        return 'Pochi la Biashara: $number';
      default:
        return null;
    }
  }
}

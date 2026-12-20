import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/result.dart';
import '../../data/repositories/business_settings_repository_impl.dart';
import '../entities/business_settings.dart';
import '../repositories/business_settings_repository.dart';

part 'business_settings_service.g.dart';

const validPaperWidthsMm = {58, 80};

@Riverpod(keepAlive: true)
BusinessSettingsService businessSettingsService(Ref ref) {
  return BusinessSettingsService(ref.watch(businessSettingsRepositoryProvider));
}

class BusinessSettingsService {
  final BusinessSettingsRepository _repository;

  BusinessSettingsService(this._repository);

  Future<BusinessSettings> get() => _repository.get();

  /// Settings > Chemist features (validated by saveChemistSettings in chemist_settings.dart).
  Future<void> updateChemistFeatures({required bool enabled, required int expiryWarningDays}) =>
      _repository.updateChemistFeatures(enabled: enabled, expiryWarningDays: expiryWarningDays);

  /// Settings > Chemist features, the pricing (validated by saveChemistSettings in chemist_settings.dart).
  Future<void> updateChemistPricing({required bool autoPrices, required int costFactor, required int wholesaleFactor}) =>
      _repository.updateChemistPricing(autoPrices: autoPrices, costFactor: costFactor, wholesaleFactor: wholesaleFactor);

  /// Settings > Shop sections (2.1.16): the switch.
  Future<void> updateCategorySections({required bool enabled}) => _repository.updateCategorySections(enabled: enabled);

  Future<Result<BusinessSettings>> update({
    required String businessName,
    String? address,
    String? phone,
    String? receiptFooter,
    required String currency,
    required int paperWidthMm,
    String? poBox,
    String? email,
    String? receiptPaymentType,
    String? receiptPaymentNumber,
    String? receiptPaymentAccount,
  }) async {
    final trimmedName = businessName.trim();
    if (trimmedName.isEmpty) return const Result.failure('Enter a business name.');
    final trimmedCurrency = currency.trim().toUpperCase();
    if (trimmedCurrency.isEmpty) return const Result.failure('Enter a currency code.');
    if (!validPaperWidthsMm.contains(paperWidthMm)) {
      return const Result.failure('Select a valid receipt paper width.');
    }
    final cleanEmail = _cleanOrNull(email);
    if (cleanEmail != null && !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(cleanEmail)) {
      return const Result.failure('Enter a valid email address, or leave it empty.');
    }
    // Payment details: one kind, with its number (digits); a Paybill may also have an account number.
    var paymentType = _cleanOrNull(receiptPaymentType);
    var paymentNumber = _cleanOrNull(receiptPaymentNumber)?.replaceAll(' ', '');
    var paymentAccount = _cleanOrNull(receiptPaymentAccount);
    if (paymentType != null && !receiptPaymentTypes.contains(paymentType)) {
      return const Result.failure('Choose how customers pay: Paybill, Buy Goods or Pochi.');
    }
    if (paymentType == null) {
      paymentNumber = null;
      paymentAccount = null;
    } else {
      if (paymentNumber == null || !RegExp(r'^\d{4,15}$').hasMatch(paymentNumber)) {
        return Result.failure(switch (paymentType) {
          'paybill' => 'Enter the Paybill number (digits only).',
          'buy_goods' => 'Enter the Buy Goods till number (digits only).',
          _ => 'Enter the Pochi la Biashara phone number (digits only).',
        });
      }
      if (paymentType != 'paybill') paymentAccount = null;
    }

    final settings = BusinessSettings(
      businessName: trimmedName,
      address: _cleanOrNull(address),
      phone: _cleanOrNull(phone),
      receiptFooter: _cleanOrNull(receiptFooter),
      currency: trimmedCurrency,
      paperWidthMm: paperWidthMm,
      poBox: _cleanOrNull(poBox),
      email: cleanEmail,
      receiptPaymentType: paymentType,
      receiptPaymentNumber: paymentNumber,
      receiptPaymentAccount: paymentAccount,
    );
    await _repository.update(settings);
    return Result.ok(settings);
  }

  String? _cleanOrNull(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}

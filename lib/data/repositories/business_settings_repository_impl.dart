import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/providers.dart';
import '../../core/utils/clock.dart';
import '../../domain/entities/business_settings.dart';
import '../../domain/repositories/business_settings_repository.dart';
import '../local/database.dart';
import '../local/daos/business_settings_dao.dart';
import '../local/sync_metadata.dart';

part 'business_settings_repository_impl.g.dart';

@Riverpod(keepAlive: true)
BusinessSettingsRepository businessSettingsRepository(Ref ref) {
  final db = ref.watch(appDatabaseProvider);
  return BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, ref.watch(syncMetadataProvider), ref.watch(clockProvider));
}

class BusinessSettingsRepositoryImpl implements BusinessSettingsRepository {
  final AppDatabase _db;
  final BusinessSettingsDao _dao;
  final SyncMetadataService _syncMeta;
  final Clock _clock;

  BusinessSettingsRepositoryImpl(this._db, this._dao, this._syncMeta, this._clock);

  BusinessSettings _toEntity(BusinessSetting row) => BusinessSettings(
        businessName: row.businessName,
        address: row.address,
        phone: row.phone,
        receiptFooter: row.receiptFooter,
        currency: row.currency,
        paperWidthMm: row.paperWidthMm,
        chemistFeatures: row.chemistFeatures ?? false,
        expiryWarningDays: row.expiryWarningDays ?? BusinessSettings.defaultExpiryWarningDays,
        poBox: _set(row.poBox),
        email: _set(row.email),
        receiptPaymentType: _set(row.receiptPaymentType),
        receiptPaymentNumber: _set(row.receiptPaymentNumber),
        receiptPaymentAccount: _set(row.receiptPaymentAccount),
        autoPrices: row.autoPrices ?? true,
        costFactor: row.costFactor ?? BusinessSettings.defaultCostFactor,
        wholesaleFactor: row.wholesaleFactor ?? BusinessSettings.defaultWholesaleFactor,
      );

  /// '' is a detail that was taken away (stored so the removal syncs - see chemistPayloadKeys): the same as none.
  static String? _set(String? value) => value == null || value.isEmpty ? null : value;

  /// What to store for one of the 2.1.5 receipt details: the value, or - when there is none - '' if the row had one
  /// (so taking it away reaches the other tills), and NULL left as it is (this till may just not know the shop's value
  /// yet: NULL is never sent, so it cannot wipe it).
  static Value<String?> _detail(String? value, String? stored) {
    if (value != null && value.isNotEmpty) return Value(value);
    return stored == null ? const Value.absent() : const Value('');
  }

  @override
  Future<BusinessSettings> get() async {
    final row = await _dao.get();
    return _toEntity(row);
  }

  @override
  Future<void> update(BusinessSettings settings) async {
    await _db.transaction(() async {
      final row = await _dao.get();
      final now = _clock.now().toIso8601String();
      final rev = await _syncMeta.nextLocalRev();
      await _dao.updateRow(
        row.id,
        BusinessSettingsCompanion(
          businessName: Value(settings.businessName),
          address: Value(settings.address),
          phone: Value(settings.phone),
          receiptFooter: Value(settings.receiptFooter),
          currency: Value(settings.currency),
          paperWidthMm: Value(settings.paperWidthMm),
          poBox: _detail(settings.poBox, row.poBox),
          email: _detail(settings.email, row.email),
          receiptPaymentType: _detail(settings.receiptPaymentType, row.receiptPaymentType),
          receiptPaymentNumber: _detail(settings.receiptPaymentNumber, row.receiptPaymentNumber),
          receiptPaymentAccount: _detail(settings.receiptPaymentAccount, row.receiptPaymentAccount),
          // chemistFeatures / expiryWarningDays / the Chemist pricing deliberately left out: the business settings form does not show them,
          // so saving it must never switch Chemist features off (see updateChemistFeatures).
          updatedAt: Value(now),
          localRev: Value(rev),
        ),
      );
    });
  }

  @override
  Future<void> updateChemistFeatures({required bool enabled, required int expiryWarningDays}) async {
    await _db.transaction(() async {
      final row = await _dao.get();
      final now = _clock.now().toIso8601String();
      final rev = await _syncMeta.nextLocalRev();
      await _dao.updateRow(
        row.id,
        BusinessSettingsCompanion(
          chemistFeatures: Value(enabled),
          expiryWarningDays: Value(expiryWarningDays),
          updatedAt: Value(now),
          localRev: Value(rev),
        ),
      );
    });
  }

  @override
  Future<void> updateCategorySections({required bool enabled}) async {
    await _db.transaction(() async {
      final row = await _dao.get();
      final now = _clock.now().toIso8601String();
      final rev = await _syncMeta.nextLocalRev();
      await _dao.updateRow(
        row.id,
        BusinessSettingsCompanion(categorySections: Value(enabled), updatedAt: Value(now), localRev: Value(rev)),
      );
    });
  }

  @override
  Future<void> updateChemistPricing({required bool autoPrices, required int costFactor, required int wholesaleFactor}) async {
    await _db.transaction(() async {
      final row = await _dao.get();
      final now = _clock.now().toIso8601String();
      final rev = await _syncMeta.nextLocalRev();
      await _dao.updateRow(
        row.id,
        BusinessSettingsCompanion(
          autoPrices: Value(autoPrices),
          costFactor: Value(costFactor),
          wholesaleFactor: Value(wholesaleFactor),
          updatedAt: Value(now),
          localRev: Value(rev),
        ),
      );
    });
  }
}

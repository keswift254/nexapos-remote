import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/sync/platform_sync_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/sync_service.dart';

/// 2.1.28: a sync the shop's server refuses outright (401/403) is noted, so LicenseService asks the server whether
/// this device is still in its shop (see removed_from_shop_test.dart). Any other failure is not.
class _Credentials implements PaystackCredentialsService {
  @override
  Future<PaystackCredentials> load() async => const PaystackCredentials(
    baseUrl: 'https://example.com/index.php',
    apiKey: 'device-key',
    currency: 'KES',
    defaultEmail: '',
  );
  @override
  Future<void> save(PaystackCredentials value) async {}
  @override
  Future<String> loadDeviceLabel() async => '';
  @override
  Future<void> saveDeviceLabel(String label) async {}
  @override
  Future<void> clearRegistration() async {}
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  SyncService answering(int status) => SyncService(
    db,
    SyncMetadataService(db),
    PlatformSyncGateway(
      MockClient(
        (_) async => http.Response(
          jsonEncode({'success': false, 'status': false, 'message': 'This device has been disabled.'}),
          status,
        ),
      ),
    ),
    _Credentials(),
  );

  for (final status in [401, 403]) {
    test('a $status from the shop server is noted once', () async {
      final sync = answering(status);
      await sync.runSyncCycle();
      expect(sync.takeRefusal(), true);
      expect(sync.takeRefusal(), false);
    });
  }

  for (final status in [409, 422, 500]) {
    test('a $status is not a refusal of the device', () async {
      final sync = answering(status);
      await sync.runSyncCycle();
      expect(sync.takeRefusal(), false);
    });
  }
}

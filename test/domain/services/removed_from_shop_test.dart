import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/secure_storage_provider.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/data/licensing/license_gateway.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/data/payments/platform_onboarding_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/shop_signin_service.dart';
import 'package:nexapos_mobile/domain/services/sync_service.dart';

import '../../support/fake_secure_storage.dart';

/// Owner, 2026-12-30: "after a device is revoked from the main shop make it return to the payments page instead of
/// remaining logged in but doing nothing". A device with no joined membership (it founded the shop, or holds a license
/// of its own - the former main device after a handover) used to stay signed in with every sync refused. Now a refused
/// sync makes the app ask the shop's server, and a device the server no longer knows lands on the payments page.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late AppDatabase db;
  late LicenseService service;
  var statusCode = 200;
  var platformCalls = 0;
  var licenseCalls = 0;
  var offline = false;
  var proxyRefusal = false;

  setUp(() async {
    installFakeSecureStorage();
    statusCode = 200;
    platformCalls = 0;
    licenseCalls = 0;
    offline = false;
    proxyRefusal = false;
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(FixedClock(DateTime.utc(2026, 12, 30, 9))),
        platformOnboardingGatewayProvider.overrideWithValue(
          PlatformOnboardingGateway(
            MockClient((_) async {
              platformCalls++;
              if (offline) throw http.ClientException('no route');
              return http.Response(
                jsonEncode({
                  'success': statusCode == 200,
                  // The server's device check refuses with {"status": false, "message": ...}.
                  'status': statusCode == 200 ? 'active' : (proxyRefusal ? null : false),
                  'shop_id': 12,
                  'is_owner': true,
                  'message': statusCode == 200 ? '' : 'This device has been disabled.',
                }),
                statusCode,
              );
            }),
          ),
        ),
        // Never the real license server: a valid license, counted.
        licenseGatewayProvider.overrideWithValue(
          LicenseGateway(
            MockClient((_) async {
              licenseCalls++;
              return http.Response(jsonEncode({'success': true, 'valid': true, 'valid_until': null}), 200);
            }),
          ),
        ),
      ],
    );
    await container
        .read(paystackCredentialsServiceProvider)
        .save(
          const PaystackCredentials(
            baseUrl: 'https://example.com/index.php',
            apiKey: 'test',
            currency: 'KES',
            defaultEmail: '',
          ),
        );
    // The shop's founding device: a license of its own, no joined membership.
    await container.read(secureStorageProvider).write(key: 'nexapos.license.activationToken', value: 'own-license');
    await db.into(db.categories).insert(
      CategoriesCompanion.insert(
        id: 'c1',
        name: 'Groceries',
        createdAt: '2026-12-30T00:00:00.000Z',
        updatedAt: '2026-12-30T00:00:00.000Z',
        localRev: 1,
        createdByDeviceId: 'device-under-test',
      ),
    );
    service = container.read(licenseServiceProvider);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  for (final code in [401, 403]) {
    test('a refused sync + the server confirming ($code) puts a founding device on the payments page', () async {
      final idBefore = await container.read(syncMetadataProvider).deviceId();
      expect(await service.hasAppAccess(), true);
      statusCode = code;
      container.read(syncServiceProvider).noteRefused();

      await service.backgroundVerify();

      expect(await service.hasAppAccess(), false, reason: 'the payments page, not "signed in but doing nothing"');
      expect(await service.hasValidCachedLicense(), false);
      expect((await service.endedLicense())?.reason, LicenseEndReason.removedFromShop,
          reason: 'the payments page says why');
      expect(await db.select(db.categories).get(), isEmpty, reason: 'the shop\'s data is cleared from the device');
      expect((await container.read(paystackCredentialsServiceProvider).load()).isConfigured, false);
      expect(await container.read(syncMetadataProvider).deviceId(), isNot(idBefore),
          reason: 'a fresh identity: the old one is disabled on the server for good');
      expect(licenseCalls, 0, reason: 'its license is put away, not checked');
    });
  }

  test('a 403 that is not the shop server\'s own refusal (a firewall in front of it) wipes nothing', () async {
    statusCode = 403;
    proxyRefusal = true;
    container.read(syncServiceProvider).noteRefused();
    await service.backgroundVerify();
    expect(platformCalls, 1);
    expect(await service.hasAppAccess(), true);
    expect(await db.select(db.categories).get(), hasLength(1));
  });

  test('a refused sync for another reason (the server still knows the device) changes nothing', () async {
    container.read(syncServiceProvider).noteRefused();
    await service.backgroundVerify();
    expect(platformCalls, 1, reason: 'the server was asked');
    expect(await service.hasAppAccess(), true);
    expect(await db.select(db.categories).get(), hasLength(1));
  });

  test('no refused sync: the server is not even asked', () async {
    await service.backgroundVerify();
    expect(platformCalls, 0);
    expect(await service.hasAppAccess(), true);
  });

  test('offline while asking: nothing is decided', () async {
    offline = true;
    container.read(syncServiceProvider).noteRefused();
    await service.backgroundVerify();
    expect(await service.hasAppAccess(), true);
    expect(await db.select(db.categories).get(), hasLength(1));
  });

  test('a refusal is asked about once', () async {
    final sync = container.read(syncServiceProvider);
    sync.noteRefused();
    expect(sync.takeRefusal(), true);
    expect(sync.takeRefusal(), false);
  });

  test('a removed device drops a waiting "make this the main device?" question', () async {
    await container.read(secureStorageProvider).write(key: shopSigninOfferKey, value: '{"token":"x"}');
    statusCode = 403;
    container.read(syncServiceProvider).noteRefused();
    await service.backgroundVerify();
    expect(await container.read(secureStorageProvider).read(key: shopSigninOfferKey), isNull);
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide User;
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/payments/platform_onboarding_gateway.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/user_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/shop_settings_gate.dart';
import 'package:nexapos_mobile/features/settings/business_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/chemist_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/shop_sections_screen.dart';

import '../../support/fake_secure_storage.dart';

/// Security check 2026-12-30 (owner: "do this"): the shop's settings - the M-Pesa number printed on receipts, the price
/// factors, the name - are changed on the main device only. The shop server refuses them from any other device; the
/// settings screens ask first and say so, instead of saving a change that would only be set aside.

class _Credentials implements PaystackCredentialsService {
  _Credentials({this.connected = true, this.unreadable = false});
  final bool connected;
  final bool unreadable;
  @override
  Future<PaystackCredentials> load() async {
    if (unreadable) throw StateError('the key store cannot be read');
    return PaystackCredentials(
      baseUrl: connected ? 'https://sync.test/index.php' : '',
      apiKey: connected ? 'device-key' : '',
      currency: 'KES',
      defaultEmail: 'x@y.z',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Membership extends Fake implements LicenseService {
  _Membership(this.joined);
  final bool joined;
  @override
  Future<bool> get isJoinedMember async => joined;
}

class _Session extends SessionNotifier {
  _Session(this.user);
  final User user;
  @override
  User? build() => user;
}

class _Clock implements Clock {
  @override
  DateTime now() => DateTime.now().toUtc();
}

/// The shop server as this device sees it: [mainDevice] is its client_status is_owner; [offline] = cannot be reached.
class _Server {
  bool mainDevice = true;
  bool offline = false;
  int asked = 0;

  PlatformOnboardingGateway gateway() => PlatformOnboardingGateway(
        MockClient((request) async {
          asked++;
          if (offline) throw http.ClientException('no route');
          expect(request.url.queryParameters['action'], 'client_status');
          return http.Response(
            jsonEncode({'success': true, 'status': 'active', 'shop_id': 12, 'is_owner': mainDevice}),
            200,
          );
        }),
      );
}

void main() {
  group('ShopSettingsGate', () {
    Future<String?> ask(_Server server, {bool connected = true, bool unreadable = false, bool joined = true}) async {
      final container = ProviderContainer(overrides: [
        paystackCredentialsServiceProvider.overrideWithValue(_Credentials(connected: connected, unreadable: unreadable)),
        platformOnboardingGatewayProvider.overrideWithValue(server.gateway()),
        licenseServiceProvider.overrideWithValue(_Membership(joined)),
      ]);
      addTearDown(container.dispose);
      return container.read(shopSettingsGateProvider).refusal();
    }

    test('the main device may change them', () async {
      final server = _Server()..mainDevice = true;
      expect(await ask(server), isNull);
      expect(server.asked, 1, reason: 'the shop server is asked each time');
    });

    test('a joined device may not, and is told where to change them', () async {
      final server = _Server()..mainDevice = false;
      expect(await ask(server), ShopSettingsGate.notMainDevice);
      expect(await ask(server, joined: false), ShopSettingsGate.notMainDevice,
          reason: "the server's word counts, not what this device remembers");
    });

    test('a device in no shop changes its own settings without asking anyone', () async {
      final server = _Server()..mainDevice = false;
      expect(await ask(server, connected: false), isNull);
      expect(server.asked, 0);
    });

    test('server unreachable: the device that founded the shop goes on, a joined device does not', () async {
      final server = _Server()..offline = true;
      expect(await ask(server, joined: false), isNull, reason: "the owner's main PC keeps its settings screen offline");
      expect(await ask(server, joined: true), ShopSettingsGate.joinedOffline);
    });

    test('a server that does not answer in time counts as unreachable', () async {
      final container = ProviderContainer(overrides: [
        paystackCredentialsServiceProvider.overrideWithValue(_Credentials()),
        platformOnboardingGatewayProvider.overrideWithValue(
          PlatformOnboardingGateway(MockClient((request) => Completer<http.Response>().future)),
        ),
        licenseServiceProvider.overrideWithValue(_Membership(true)),
      ]);
      addTearDown(container.dispose);
      final gate = Provider((ref) => ShopSettingsGate(ref, wait: const Duration(milliseconds: 50)));
      final started = DateTime.now();
      expect(await container.read(gate).refusal(), ShopSettingsGate.joinedOffline);
      expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));
      expect(container.read(shopSettingsGateProvider).wait, const Duration(seconds: 8),
          reason: 'Save waits 8 seconds, not the 25 a server call may take');
    });

    test('till phones: only the server saying "not the main device" refuses; unreachable lets the set-up say so itself', () async {
      Future<String?> tillPhone(_Server server, {bool connected = true, bool joined = true}) async {
        final container = ProviderContainer(overrides: [
          paystackCredentialsServiceProvider.overrideWithValue(_Credentials(connected: connected)),
          platformOnboardingGatewayProvider.overrideWithValue(server.gateway()),
          licenseServiceProvider.overrideWithValue(_Membership(joined)),
        ]);
        addTearDown(container.dispose);
        return container.read(shopSettingsGateProvider).tillPhoneRefusal();
      }

      expect(await tillPhone(_Server()..mainDevice = true), isNull);
      expect(await tillPhone(_Server()..mainDevice = false), ShopSettingsGate.tillPhoneNotMainDevice);
      expect(await tillPhone(_Server()..offline = true), isNull);
      expect(await tillPhone(_Server()..mainDevice = false, connected: false), isNull);
      expect(ShopSettingsGate.tillPhoneNotMainDevice, contains('M-Pesa messages from this phone'));
    });

    test("a shop connection that cannot be read does not block the screen (the server still refuses)", () async {
      final server = _Server()..mainDevice = false;
      expect(await ask(server, unreadable: true), isNull);
      expect(server.asked, 0);
    });
  });

  group('the settings screens', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _Server server;

    Future<void> setUpShop(WidgetTester tester, {required bool mainDevice}) async {
      installFakeSecureStorage(); // the printer settings on the Business details screen
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final meta = SyncMetadataService(db);
      final clock = _Clock();
      final ids = UuidIdGenerator();
      late User owner;
      await tester.runAsync(() async {
        await BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, meta, clock)
            .updateChemistFeatures(enabled: false, expiryWarningDays: 90);
        owner = (await AuthService(UserRepositoryImpl(db, db.usersDao, meta, clock, ids), ids).createUser(
          name: 'Owner',
          username: 'owner',
          password: 'long-password',
          role: UserRole.admin,
        ))
            .when(ok: (u) => u, failure: (m) => throw StateError(m));
      });
      server = _Server()..mainDevice = mainDevice;
      container = ProviderContainer(overrides: [
        sessionProvider.overrideWith(() => _Session(owner)),
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(clock),
        paystackCredentialsServiceProvider.overrideWithValue(_Credentials()),
        platformOnboardingGatewayProvider.overrideWithValue(server.gateway()),
        licenseServiceProvider.overrideWithValue(_Membership(true)),
      ]);
      addTearDown(container.dispose);
    }

    Future<void> show(WidgetTester tester, Widget screen) async {
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(home: screen)));
      await settle(tester);
    }

    Future<BusinessSetting> stored(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!;

    Finder field(String label) => find.widgetWithText(TextFormField, label);

    testWidgets('Business details on a joined device: nothing saved, told to use the main device', (tester) async {
      await setUpShop(tester, mainDevice: false);
      final before = await stored(tester);
      await show(tester, const BusinessSettingsScreen());
      await tester.enterText(field('Business name'), 'Someone else');
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await settle(tester);
      expect(find.text(ShopSettingsGate.notMainDevice), findsOneWidget);
      final after = await stored(tester);
      expect(after.businessName, before.businessName);
      expect(after.localRev, before.localRev, reason: 'nothing for the server to refuse');
      expect(server.asked, 1);
    });

    testWidgets('Business details on the main device: saved', (tester) async {
      await setUpShop(tester, mainDevice: true);
      await show(tester, const BusinessSettingsScreen());
      await tester.enterText(field('Business name'), 'The main shop');
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await settle(tester);
      expect(find.text('Settings saved.'), findsOneWidget);
      expect((await stored(tester)).businessName, 'The main shop');
    });

    testWidgets('Chemist features on a joined device: nothing saved, told to use the main device', (tester) async {
      await setUpShop(tester, mainDevice: false);
      final before = await stored(tester);
      await show(tester, const ChemistSettingsScreen());
      await tester.tap(find.byKey(const Key('chemist-switch')));
      await tester.ensureVisible(find.byKey(const Key('chemist-save')));
      await tester.tap(find.byKey(const Key('chemist-save')));
      await settle(tester);
      expect(find.text(ShopSettingsGate.notMainDevice), findsOneWidget);
      final after = await stored(tester);
      expect(after.chemistFeatures, isFalse);
      expect(after.localRev, before.localRev);
    });

    testWidgets('Shop sections on a joined device: not turned on, told to use the main device', (tester) async {
      await setUpShop(tester, mainDevice: false);
      final before = await stored(tester);
      await show(tester, const ShopSectionsScreen());
      await tester.tap(find.byKey(const Key('shop-sections-switch')));
      await settle(tester);
      expect(find.text(ShopSettingsGate.notMainDevice), findsOneWidget);
      final after = await stored(tester);
      expect(after.categorySections, before.categorySections);
      expect(after.categorySections, isNot(true));
      expect(after.localRev, before.localRev);
    });

    testWidgets('Shop sections on the main device: turned on', (tester) async {
      await setUpShop(tester, mainDevice: true);
      await show(tester, const ShopSectionsScreen());
      await tester.tap(find.byKey(const Key('shop-sections-switch')));
      await settle(tester);
      expect((await stored(tester)).categorySections, isTrue);
    });
  });
}

/// Lets the database's and the fake server's work (outside the fake clock) finish, then draws again.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }
}

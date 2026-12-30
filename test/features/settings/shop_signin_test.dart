import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/secure_storage_provider.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, User;
import 'package:nexapos_mobile/data/payments/platform_http_client.dart';
import 'package:nexapos_mobile/data/payments/platform_onboarding_gateway.dart';
import 'package:nexapos_mobile/data/update/update_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/shop_signin_service.dart';
import 'package:nexapos_mobile/domain/services/update_service.dart';
import 'package:nexapos_mobile/core/result.dart';
import 'package:nexapos_mobile/features/auth/login_screen.dart';
import 'package:nexapos_mobile/features/settings/device_sync_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/sync_health_banner.dart';

import '../../support/fake_secure_storage.dart';

/// Sign in on a new device with the shop's email and authenticator code (owner, 2026-12-30), and updates from the
/// sign-in screen: the gateway, the waiting "make this the main device?" question, the main device's card in Sync &
/// Invites, the join screen, and the sign-in screen.

class _Admin extends SessionNotifier {
  @override
  User? build() => const User(
    id: 'admin-1',
    role: UserRole.admin,
    name: 'Owner',
    username: 'owner',
    passwordHash: '',
    status: 'active',
  );
}

class _Updates implements UpdateService {
  _Updates(this.result);
  UpdateCheckResult result;
  int checks = 0;
  @override
  Future<UpdateCheckResult> checkForUpdate() async {
    checks++;
    return result;
  }

  @override
  Future<Result<void>> install(LatestVersionInfo info, {void Function(double)? onProgress}) async =>
      const Result.ok(null);
}

http.Response _json(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

const _credentials = PaystackCredentials(
  baseUrl: 'https://sync.example.test/index.php',
  apiKey: 'test-key',
  currency: 'KES',
  defaultEmail: '',
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the gateway', () {
    test('turning on sends the email, the key and a code with the device key', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({'success': true, 'enabled': true, 'email': 'owner@shop.test'});
      }));
      final status = await gateway.turnOnShopSignin(
        baseUrl: 'https://sync.example.test/index.php',
        apiKey: 'k1',
        email: 'owner@shop.test',
        secret: 'JBSWY3DPEHPK3PXP',
        code: '123456',
      );
      expect(seen.method, 'POST');
      expect(seen.url.queryParameters['action'], 'shop_signin');
      expect(seen.headers['Authorization'], 'Bearer k1');
      expect(jsonDecode(seen.body), {'email': 'owner@shop.test', 'secret': 'JBSWY3DPEHPK3PXP', 'code': '123456'});
      expect(status.enabled, isTrue);
      expect(status.email, 'owner@shop.test');
    });

    test('signing in reads the shop, the one-time grant and the main device (its time is UTC)', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({
          'success': true,
          'shop_id': 12,
          'primary_token': 'a' * 64,
          'grant_hours': 24,
          'primary': {'label': 'Counter PC', 'last_seen_at': '2026-12-30 06:15:00'},
        });
      }));
      final joined = await gateway.shopSigninJoin(
        baseUrl: 'https://sync.example.test/index.php',
        apiKey: 'k2',
        email: ' owner@shop.test ',
        code: ' 123456 ',
      );
      expect(seen.url.queryParameters['action'], 'shop_signin_join');
      expect(jsonDecode(seen.body), {'email': 'owner@shop.test', 'code': '123456'});
      expect(joined.shopId, 12);
      expect(joined.primaryToken, 'a' * 64);
      expect(joined.primaryLabel, 'Counter PC');
      expect(joined.primaryLastSeen, DateTime.utc(2026, 12, 30, 6, 15));
    });

    test('a web device gets no grant', () async {
      final gateway = PlatformOnboardingGateway(MockClient((request) async =>
          _json({'success': true, 'shop_id': 12, 'primary_token': null, 'grant_hours': 24, 'primary': null})));
      final joined = await gateway.shopSigninJoin(baseUrl: 'https://x.test/index.php', apiKey: 'k', email: 'a@b.co', code: '1');
      expect(joined.primaryToken, isNull);
      expect(joined.primaryLabel, '');
    });

    test('a wrong code carries the server\'s words', () async {
      final gateway = PlatformOnboardingGateway(MockClient((request) async =>
          _json({'success': false, 'message': 'The email or authenticator code is wrong.'}, 422)));
      expect(
        () => gateway.shopSigninJoin(baseUrl: 'https://x.test/index.php', apiKey: 'k', email: 'a@b.co', code: '1'),
        throwsA(predicate((e) => e is PaystackException && e.statusCode == 422 && e.message.contains('wrong'))),
      );
    });

    test('taking over posts the grant and reads who left', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({'success': true, 'removed': ['Counter PC']});
      }));
      final removed = await gateway.takePrimaryWithSignin(baseUrl: 'https://x.test/index.php', apiKey: 'k', token: 't');
      expect(seen.url.queryParameters['action'], 'shop_signin_take_primary');
      expect(jsonDecode(seen.body), {'token': 't'});
      expect(removed, ['Counter PC']);
    });
  });

  group('the waiting question', () {
    late ProviderContainer container;
    late FixedClock clock;
    var answer = 200;
    var offline = false;

    setUp(() async {
      installFakeSecureStorage();
      clock = FixedClock(DateTime.utc(2026, 12, 30, 9));
      answer = 200;
      offline = false;
      container = ProviderContainer(overrides: [
        clockProvider.overrideWithValue(clock),
        platformOnboardingGatewayProvider.overrideWithValue(PlatformOnboardingGateway(MockClient((request) async {
          if (offline) throw http.ClientException('no route');
          return answer == 200
              ? _json({'success': true, 'removed': ['Counter PC']})
              : _json({'success': false, 'message': 'This sign-in can no longer make this device the main device.'}, answer);
        }))),
      ]);
      await container.read(paystackCredentialsServiceProvider).save(_credentials);
    });
    tearDown(() => container.dispose());

    ShopSigninJoin joined({String? token = 'tok'}) =>
        ShopSigninJoin(shopId: 12, primaryToken: token, grantHours: 24, primaryLabel: 'Counter PC');

    test('kept after signing in, until a few minutes before the grant ends', () async {
      final service = container.read(shopSigninServiceProvider);
      await service.saveOffer(joined(), ' owner@shop.test ');
      final offer = await service.pendingOffer();
      expect(offer?.token, 'tok');
      expect(offer?.email, 'owner@shop.test');
      expect(offer?.primaryLabel, 'Counter PC');
      clock.advance(const Duration(hours: 23, minutes: 50));
      expect(await service.pendingOffer(), isNotNull);
      clock.advance(const Duration(minutes: 6));
      expect(await service.pendingOffer(), isNull, reason: 'past its time');
      expect(await container.read(secureStorageProvider).read(key: shopSigninOfferKey), isNull, reason: 'and dropped');
    });

    test('a web device signed in without a grant: nothing to ask', () async {
      final service = container.read(shopSigninServiceProvider);
      await service.saveOffer(joined(token: null), 'owner@shop.test');
      expect(await service.pendingOffer(), isNull);
    });

    test('taking over drops the question', () async {
      final service = container.read(shopSigninServiceProvider);
      await service.saveOffer(joined(), 'owner@shop.test');
      final removed = await service.takePrimary((await service.pendingOffer())!);
      expect(removed, ['Counter PC']);
      expect(await service.pendingOffer(), isNull);
    });

    test('a grant the server no longer takes is dropped; offline keeps it for later', () async {
      final service = container.read(shopSigninServiceProvider);
      await service.saveOffer(joined(), 'owner@shop.test');
      offline = true;
      await expectLater(service.takePrimary((await service.pendingOffer())!), throwsA(isA<PaystackOfflineException>()));
      expect(await service.pendingOffer(), isNotNull);
      offline = false;
      answer = 422;
      await expectLater(service.takePrimary((await service.pendingOffer())!), throwsA(isA<PaystackException>()));
      expect(await service.pendingOffer(), isNull);
    });
  });

  group('Sync & Invites on the main device', () {
    late AppDatabase db;
    late ProviderContainer container;
    late List<String> calls;
    late http.Response Function() statusAnswer;

    void build() {
      installFakeSecureStorage();
      db = AppDatabase(NativeDatabase.memory());
      calls = [];
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        sessionProvider.overrideWith(_Admin.new),
        currentPaymentCredentialsProvider.overrideWith((ref) async => _credentials),
        syncNoticeProvider.overrideWith((ref) async => null),
        platformOnboardingGatewayProvider.overrideWith((ref) => PlatformOnboardingGateway(MockClient((request) async {
          final action = request.url.queryParameters['action'] ?? '';
          calls.add('${request.method} $action');
          if (action == 'shop_signin') {
            return request.method == 'GET' ? statusAnswer() : _json({'success': true, 'enabled': true, 'email': 'x@y.co'});
          }
          return _json({'success': false, 'message': 'not in this test'}, 404);
        }))),
      ]);
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: DeviceSyncScreen()),
      ));
      await _settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    }

    testWidgets('the card says whether it is on, with the email', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': true, 'email': 'owner@shop.test'});
      await open(tester);
      expect(find.text('Sign in on new devices'), findsOneWidget);
      expect(find.text('On - sign in with owner@shop.test'), findsOneWidget);
      expect(find.text('Change email'), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-turn-off')), findsOneWidget);
      expect(calls.where((c) => c.startsWith('GET shop_signin')).length, 1);
      await close(tester);
    });

    testWidgets('a till that is not the main device hears so, with no button', (tester) async {
      build();
      statusAnswer = () => _json({'success': false, 'message': 'Only the shop\'s main device can turn on signing in from new devices.'}, 403);
      await open(tester);
      expect(find.byKey(const Key('shop-signin-not-main')), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-turn-on')), findsNothing);
      await close(tester);
    });

    testWidgets('turning on asks the email, then the administrator\'s password and code; cancelling sends nothing',
        (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': null});
      await open(tester);
      expect(find.text('Off'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('shop-signin-turn-on')));
      await tester.tap(find.byKey(const Key('shop-signin-turn-on')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('signin-setup-email')), 'owner@shop.test');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(find.text(turnOnShopSigninAction), findsOneWidget, reason: 'the approval dialog');
      expect(calls.contains('POST shop_signin'), isFalse, reason: 'nothing sent before approval');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls.contains('POST shop_signin'), isFalse);
      await close(tester);
    });

    testWidgets('a bad email is caught before any password', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': null});
      await open(tester);
      await tester.ensureVisible(find.byKey(const Key('shop-signin-turn-on')));
      await tester.tap(find.byKey(const Key('shop-signin-turn-on')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('signin-setup-email')), 'not an email');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(find.text(turnOnShopSigninAction), findsNothing);
      await close(tester);
    });
  });

  group('the join screen', () {
    late AppDatabase db;
    late ProviderContainer container;
    late List<String> calls;

    Future<void> open(WidgetTester tester) async {
      installFakeSecureStorage();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      calls = [];
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        currentPaymentCredentialsProvider.overrideWith((ref) async => const PaystackCredentials(
              baseUrl: '',
              apiKey: '',
              currency: 'KES',
              defaultEmail: '',
            )),
        syncNoticeProvider.overrideWith((ref) async => null),
        platformOnboardingGatewayProvider.overrideWith((ref) => PlatformOnboardingGateway(MockClient((request) async {
          calls.add(request.url.queryParameters['action'] ?? '');
          return _json({'success': false, 'message': 'not in this test'}, 404);
        }))),
      ]);
      tester.view.physicalSize = const Size(900, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: DeviceSyncScreen(joinOnly: true)),
      ));
      await _settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    }

    testWidgets('offers signing in with the shop\'s email next to the invite code', (tester) async {
      await open(tester);
      expect(find.text('Sign in with the shop\'s email'), findsOneWidget);
      expect(find.byKey(const Key('signin-email')), findsOneWidget);
      expect(find.byKey(const Key('signin-code')), findsOneWidget);
      expect(find.text('Or use an invite code from the main device'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a code that is not 6 digits is caught before anything is sent', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField).first, 'Counter 2');
      await tester.enterText(find.byKey(const Key('signin-email')), 'owner@shop.test');
      await tester.enterText(find.byKey(const Key('signin-code')), '12345');
      final before = List<String>.of(calls);
      await tester.ensureVisible(find.byKey(const Key('signin-join')));
      await tester.tap(find.byKey(const Key('signin-join')));
      await _settle(tester);
      expect(find.text('Enter the 6-digit code from your authenticator app.'), findsOneWidget);
      expect(calls, before, reason: 'no registration, no sign-in');
      await close(tester);
    });
  });

  group('the sign-in screen', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _Updates updates;

    Future<void> open(WidgetTester tester, {UpdateCheckResult? result, bool offer = false}) async {
      installFakeSecureStorage();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      updates = _Updates(result ?? const UpdateCheckResult(currentVersion: '2.1.28', updateAvailable: false));
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        updateServiceProvider.overrideWith((ref) => updates),
        clockProvider.overrideWithValue(FixedClock(DateTime.utc(2026, 12, 30, 9))),
      ]);
      if (offer) {
        await container.read(shopSigninServiceProvider).saveOffer(
              const ShopSigninJoin(shopId: 12, primaryToken: 'tok', grantHours: 24, primaryLabel: 'Counter PC'),
              'owner@shop.test',
            );
      }
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: LoginScreen()),
      ));
      await _settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    }

    testWidgets('an update can be installed before signing in', (tester) async {
      await open(
        tester,
        result: const UpdateCheckResult(
          currentVersion: '2.1.27',
          updateAvailable: true,
          latest: LatestVersionInfo(version: '2.1.28', androidUrl: 'https://downloads.example/a.apk'),
        ),
      );
      expect(updates.checks, greaterThanOrEqualTo(1), reason: 'asked when the screen opens');
      expect(find.text('Update available: 2.1.28'), findsOneWidget);
      expect(find.text('You can update this device right now, before signing in.'), findsOneWidget);
      expect(find.byKey(const Key('activation-update-install')), findsOneWidget);
      await close(tester);
    });

    testWidgets('Check for updates says when it is up to date', (tester) async {
      await open(tester);
      expect(find.byKey(const Key('activation-update')), findsNothing);
      final before = updates.checks;
      await tester.tap(find.byKey(const Key('login-check-update')));
      await _settle(tester);
      expect(updates.checks, before + 1);
      expect(find.text('NexaPOS is up to date (version 2.1.28).'), findsOneWidget);
      await close(tester);
    });

    testWidgets('no sign-in to the shop by email: no question', (tester) async {
      await open(tester);
      expect(find.byKey(const Key('main-device-offer')), findsNothing);
      await close(tester);
    });

    testWidgets('after signing in by email: asks to make this the main device; Later keeps the question',
        (tester) async {
      await open(tester, offer: true);
      expect(find.byKey(const Key('main-device-offer')), findsOneWidget);
      expect(find.textContaining('"Counter PC"'), findsOneWidget);
      expect(find.textContaining('leaves the shop'), findsOneWidget);
      await tester.tap(find.byKey(const Key('main-device-offer-later')));
      await _settle(tester);
      expect(find.byKey(const Key('main-device-offer')), findsNothing);
      expect(await tester.runAsync(() => container.read(shopSigninServiceProvider).pendingOffer()), isNotNull);
      await close(tester);
    });

    testWidgets('No drops the question for good', (tester) async {
      await open(tester, offer: true);
      await tester.tap(find.byKey(const Key('main-device-offer-no')));
      await _settle(tester);
      expect(await tester.runAsync(() => container.read(shopSigninServiceProvider).pendingOffer()), isNull);
      await close(tester);
    });
  });
}

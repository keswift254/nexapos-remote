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
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/sensitive_action_service.dart';
import 'package:nexapos_mobile/domain/services/sync_service.dart';
import 'package:nexapos_mobile/data/sync/platform_sync_gateway.dart' show platformSyncGatewayProvider;
import 'package:nexapos_mobile/features/auth/login_screen.dart';
import 'package:nexapos_mobile/features/settings/device_sync_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/shop_signin_setup.dart';
import 'package:nexapos_mobile/features/settings/sync_health_banner.dart';
import 'package:otp/otp.dart';

import '../../support/fake_secure_storage.dart';

/// Sign in on a new device with the shop's email (owner, 2026-12-30; on by default with an emailed code since 2.1.30,
/// owner 2027-01-02), and updates from the sign-in screen: the gateway, setting the shop's email (the administrator's
/// password, a code, their authenticator), the waiting "make this the main device?" question, the main device's card in
/// Sync & Invites, the dashboard's card, the join screen, and the sign-in screen.

/// The administrator's password check, without a real user: 'right' is right. No authenticator on this device.
class _Passwords implements SensitiveActionService {
  final tried = <String>[];

  @override
  Future<bool> isEnrolled(String id) async => false;

  @override
  Future<String> verifyPassword(String username, String password, {Set<UserRole> roles = administratorsOnly}) async {
    tried.add('$username:$password');
    if (password != 'right') throw StateError('Administrator credentials were not accepted.');
    return 'admin-1';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

class _Cashier extends SessionNotifier {
  @override
  User? build() => const User(
    id: 'cashier-1',
    role: UserRole.cashier,
    name: 'Till',
    username: 'till',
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
    test('the status carries the email, whether a code proved it, the authenticator and what to ask', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({
          'success': true,
          'enabled': false,
          'email': null,
          'email_confirmed': false,
          'authenticator': false,
          'needs_email': true,
          'suggested_email': 'paid@shop.test',
        });
      }));
      final status = await gateway.shopSigninStatus(baseUrl: 'https://sync.example.test/index.php', apiKey: 'k1');
      expect(seen.method, 'GET');
      expect(seen.url.queryParameters['action'], 'shop_signin');
      expect(seen.headers['Authorization'], 'Bearer k1');
      expect(status.enabled, isFalse);
      expect(status.needsEmail, isTrue);
      expect(status.suggestedEmail, 'paid@shop.test');
      final on = ShopSigninStatus.fromJson(
          {'enabled': true, 'email': 'o@s.test', 'email_confirmed': true, 'authenticator': true, 'needs_email': false});
      expect([on.enabled, on.emailConfirmed, on.authenticator, on.needsEmail], [true, true, true, false]);
      final old = ShopSigninStatus.fromJson({'enabled': true, 'email': 'o@s.test'});
      expect([old.emailConfirmed, old.authenticator, old.needsEmail], [false, false, false],
          reason: 'a 2.1.29 server answer reads as not confirmed');
    });

    test('setting the email: the administrator and password, then the code (with the authenticator key when given)',
        () async {
      final seen = <http.Request>[];
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen.add(request);
        return request.url.queryParameters['action'] == 'shop_signin_email_start'
            ? _json({'success': true, 'email': 'o@s.test', 'minutes': 15})
            : _json({'success': true, 'enabled': true, 'email': 'o@s.test', 'email_confirmed': true, 'authenticator': true});
      }));
      const base = 'https://sync.example.test/index.php';
      expect(await gateway.startShopSigninEmail(baseUrl: base, apiKey: 'k', email: ' o@s.test ', userId: 'u1', password: 'pw'), 15);
      expect(seen.last.url.queryParameters['action'], 'shop_signin_email_start');
      expect(jsonDecode(seen.last.body), {'email': 'o@s.test', 'user_id': 'u1', 'password': 'pw'});
      await gateway.confirmShopSigninEmail(baseUrl: base, apiKey: 'k', email: 'o@s.test', code: ' 123456 ');
      expect(seen.last.url.queryParameters['action'], 'shop_signin_email_confirm');
      expect(jsonDecode(seen.last.body), {'email': 'o@s.test', 'code': '123456'}, reason: 'no key when none is given');
      final status = await gateway.confirmShopSigninEmail(
          baseUrl: base, apiKey: 'k', email: 'o@s.test', code: '123456', secret: 'JBSWY3DPEHPK3PXP', secretCode: '654321');
      expect(jsonDecode(seen.last.body),
          {'email': 'o@s.test', 'code': '123456', 'secret': 'JBSWY3DPEHPK3PXP', 'secret_code': '654321'});
      expect(status.authenticator, isTrue);
      await gateway.setShopSigninAuthenticator(baseUrl: base, apiKey: 'k', userId: 'u1', password: 'pw');
      expect(seen.last.url.queryParameters['action'], 'shop_signin_authenticator');
      expect(jsonDecode(seen.last.body), {'user_id': 'u1', 'password': 'pw', 'remove': true});
      await gateway.setShopSigninAuthenticator(
          baseUrl: base, apiKey: 'k', userId: 'u1', password: 'pw', secret: 'JBSWY3DPEHPK3PXP', code: '111111');
      expect(jsonDecode(seen.last.body), {'user_id': 'u1', 'password': 'pw', 'secret': 'JBSWY3DPEHPK3PXP', 'code': '111111'});
      await gateway.switchShopSignin(baseUrl: base, apiKey: 'k', on: false);
      expect(seen.last.url.queryParameters['action'], 'shop_signin');
      expect(jsonDecode(seen.last.body), {'enabled': false});
    });

    test('a new device asks for a code: the server\'s words come back', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({'success': true, 'minutes': 15, 'message': 'If this email is set up for signing in, a code has been sent to it.'});
      }));
      final words = await gateway.requestShopSigninCode(baseUrl: 'https://x.test/index.php', apiKey: 'k3', email: ' o@s.test ');
      expect(seen.url.queryParameters['action'], 'shop_signin_code');
      expect(seen.headers['Authorization'], 'Bearer k3');
      expect(jsonDecode(seen.body), {'email': 'o@s.test'});
      expect(words, contains('a code has been sent'));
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
        emailCode: ' 123456 ',
      );
      expect(seen.url.queryParameters['action'], 'shop_signin_join');
      expect(jsonDecode(seen.body), {'email': 'owner@shop.test', 'email_code': '123456'}, reason: 'no authenticator code unless given');
      await gateway.shopSigninJoin(
        baseUrl: 'https://sync.example.test/index.php',
        apiKey: 'k2',
        email: 'owner@shop.test',
        emailCode: '123456',
        code: ' 654321 ',
      );
      expect(jsonDecode(seen.body), {'email': 'owner@shop.test', 'email_code': '123456', 'code': '654321'});
      expect(joined.shopId, 12);
      expect(joined.primaryToken, 'a' * 64);
      expect(joined.primaryLabel, 'Counter PC');
      expect(joined.primaryLastSeen, DateTime.utc(2026, 12, 30, 6, 15));
    });

    test('a web device gets no grant', () async {
      final gateway = PlatformOnboardingGateway(MockClient((request) async =>
          _json({'success': true, 'shop_id': 12, 'primary_token': null, 'grant_hours': 24, 'primary': null})));
      final joined = await gateway.shopSigninJoin(baseUrl: 'https://x.test/index.php', apiKey: 'k', email: 'a@b.co', emailCode: '1');
      expect(joined.primaryToken, isNull);
      expect(joined.primaryLabel, '');
    });

    test('a wrong code carries the server\'s words; "the authenticator too" carries its reason', () async {
      var answer = _json({'success': false, 'message': 'The email or code is wrong.'}, 422);
      final gateway = PlatformOnboardingGateway(MockClient((request) async => answer));
      await expectLater(
        gateway.shopSigninJoin(baseUrl: 'https://x.test/index.php', apiKey: 'k', email: 'a@b.co', emailCode: '1'),
        throwsA(predicate((e) => e is PaystackException && e.statusCode == 422 && e.message.contains('wrong'))),
      );
      answer = _json({
        'success': false,
        'reason': 'authenticator_required',
        'message': 'Now enter the code from the shop administrator\'s authenticator app.',
      }, 422);
      await expectLater(
        gateway.shopSigninJoin(baseUrl: 'https://x.test/index.php', apiKey: 'k', email: 'a@b.co', emailCode: '1'),
        throwsA(predicate((e) => e is PaystackException && e.body?['reason'] == shopSigninAuthenticatorRequired)),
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

  group('setting the shop\'s email (a real administrator on this device)', () {
    late AppDatabase db;
    late ProviderContainer container;
    late FixedClock clock;
    late List<http.Request> seen;
    late User admin;
    const key = 'JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP';
    String code() => OTP.generateTOTPCodeString(key, clock.now().millisecondsSinceEpoch, algorithm: Algorithm.SHA1, isGoogle: true);

    setUp(() async {
      installFakeSecureStorage();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      clock = FixedClock(DateTime.utc(2027, 1, 2, 9));
      seen = [];
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        clockProvider.overrideWithValue(clock),
        platformOnboardingGatewayProvider.overrideWithValue(PlatformOnboardingGateway(MockClient((request) async {
          seen.add(request);
          return request.url.queryParameters['action'] == 'shop_signin_email_start'
              ? _json({'success': true, 'email': 'owner@shop.test', 'minutes': 15})
              : _json({'success': true, 'enabled': true, 'email': 'owner@shop.test', 'email_confirmed': true});
        }))),
      ]);
      final made = await container.read(authServiceProvider).createUser(
        name: 'Owner', username: 'owner', password: 'long-password', role: UserRole.admin);
      admin = made.when(ok: (u) => u, failure: (e) => throw StateError(e));
      await container.read(sessionProvider.notifier).login('owner', 'long-password');
      expect(container.read(sessionProvider)?.id, admin.id);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('no authenticator here: the password is checked on this device first, then sent with the email', () async {
      final service = container.read(shopSigninServiceProvider);
      expect(await service.hasAuthenticator(), isFalse);
      await expectLater(service.startEmail(email: 'owner@shop.test', password: 'wrong', credentials: _credentials), throwsStateError);
      await expectLater(service.startEmail(email: 'not an email', password: 'long-password', credentials: _credentials), throwsStateError);
      expect(seen, isEmpty, reason: 'nothing leaves this device on a wrong password or email');
      final pending = await service.startEmail(email: ' Owner@Shop.test ', password: 'long-password', credentials: _credentials);
      expect(jsonDecode(seen.last.body), {'email': 'owner@shop.test', 'user_id': admin.id, 'password': 'long-password'});
      expect(pending.secret, isNull);
      await expectLater(service.confirmEmail(pending, '12345', credentials: _credentials), throwsStateError);
      final status = await service.confirmEmail(pending, ' 123 456 ', credentials: _credentials);
      expect(jsonDecode(seen.last.body), {'email': 'owner@shop.test', 'code': '123456'}, reason: 'no authenticator key');
      expect(status.enabled, isTrue);
    });

    test('with an authenticator here: its code is asked, and its key goes with the emailed code', () async {
      final sensitive = container.read(sensitiveActionProvider);
      await sensitive.approve(username: 'owner', password: 'long-password', code: code(), action: 'x', enrollmentSecret: key);
      clock.advance(const Duration(seconds: 31));
      final service = container.read(shopSigninServiceProvider);
      expect(await service.hasAuthenticator(), isTrue);
      await expectLater(
        service.startEmail(email: 'owner@shop.test', password: 'long-password', authenticatorCode: '000000', credentials: _credentials),
        throwsStateError,
      );
      expect(seen, isEmpty);
      clock.advance(const Duration(seconds: 31));
      final pending = await service.startEmail(
          email: 'owner@shop.test', password: 'long-password', authenticatorCode: code(), credentials: _credentials);
      expect(pending.secret, key);
      clock.advance(const Duration(minutes: 7)); // the email took a while: the key is still held, a fresh code is made
      await service.confirmEmail(pending, '123456', credentials: _credentials);
      expect(jsonDecode(seen.last.body), {'email': 'owner@shop.test', 'code': '123456', 'secret': key, 'secret_code': code()});
    });

    test('"Later" on the dashboard card lasts a day; confirming an email clears it', () async {
      final service = container.read(shopSigninServiceProvider);
      expect(await service.emailCardPutOff(), isFalse);
      await service.putOffEmailCard();
      expect(await service.emailCardPutOff(), isTrue);
      clock.advance(const Duration(hours: 23));
      expect(await service.emailCardPutOff(), isTrue);
      clock.advance(const Duration(hours: 2));
      expect(await service.emailCardPutOff(), isFalse);
      await service.putOffEmailCard();
      final pending = await service.startEmail(email: 'owner@shop.test', password: 'long-password', credentials: _credentials);
      await service.confirmEmail(pending, '123456', credentials: _credentials);
      expect(await service.emailCardPutOff(), isFalse);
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
    late List<Map<String, dynamic>> bodies;
    late http.Response Function() statusAnswer;
    late _Passwords passwords;

    void build() {
      installFakeSecureStorage();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      calls = [];
      bodies = [];
      passwords = _Passwords();
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        sessionProvider.overrideWith(_Admin.new),
        sensitiveActionProvider.overrideWithValue(passwords),
        currentPaymentCredentialsProvider.overrideWith((ref) async => _credentials),
        syncNoticeProvider.overrideWith((ref) async => null),
        platformOnboardingGatewayProvider.overrideWith((ref) => PlatformOnboardingGateway(MockClient((request) async {
          final action = request.url.queryParameters['action'] ?? '';
          calls.add('${request.method} $action');
          if (request.method == 'POST') bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (action == 'shop_signin') {
            return request.method == 'GET'
                ? statusAnswer()
                : _json({'success': true, 'enabled': false, 'email': 'owner@shop.test', 'email_confirmed': true});
          }
          if (action == 'shop_signin_email_start') return _json({'success': true, 'email': 'owner@shop.test', 'minutes': 15});
          if (action == 'shop_signin_email_confirm') {
            return _json({'success': true, 'enabled': true, 'email': 'owner@shop.test', 'email_confirmed': true, 'authenticator': false});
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

    testWidgets('on and confirmed: the email, what a new device needs, change and turn off', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': true, 'email': 'owner@shop.test', 'email_confirmed': true, 'authenticator': true});
      await open(tester);
      expect(find.text('Sign in on new devices'), findsOneWidget);
      expect(find.text('On - sign in with owner@shop.test'), findsOneWidget);
      expect(find.text('A new device also needs the code from the administrator\'s authenticator app.'), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-unconfirmed')), findsNothing);
      expect(find.text('Change email'), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-remove-authenticator')), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-turn-off')), findsOneWidget);
      expect(calls.where((c) => c.startsWith('GET shop_signin')).length, 1);
      await close(tester);
    });

    testWidgets('an email set in 2.1.28/2.1.29 and never confirmed: says so and offers to confirm it', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': true, 'email': 'owner@shop.test', 'authenticator': true});
      await open(tester);
      expect(find.byKey(const Key('shop-signin-unconfirmed')), findsOneWidget);
      expect(find.text('Confirm or change email'), findsOneWidget);
      await close(tester);
    });

    testWidgets('no email yet: off, with a button to set it (offering the email the license was bought with)', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': null, 'needs_email': true, 'suggested_email': 'paid@shop.test'});
      await open(tester);
      expect(find.text('Off - set the shop\'s email to turn it on'), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-turn-off')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('shop-signin-turn-on')));
      await tester.tap(find.byKey(const Key('shop-signin-turn-on')));
      await _settle(tester);
      expect(find.widgetWithText(TextField, 'paid@shop.test'), findsOneWidget, reason: 'the purchase email is filled in');
      expect(find.byKey(const Key('signin-setup-authenticator')), findsNothing, reason: 'no authenticator on this device');
      await close(tester);
    });

    testWidgets('setting the email: a wrong password sends nothing; the right one sends a code; the code turns it on',
        (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': null, 'needs_email': true});
      await open(tester);
      await tester.ensureVisible(find.byKey(const Key('shop-signin-turn-on')));
      await tester.tap(find.byKey(const Key('shop-signin-turn-on')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('signin-setup-email')), 'not an email');
      await tester.enterText(find.byKey(const Key('signin-setup-password')), 'right');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('signin-setup-email')), 'Owner@Shop.test');
      await tester.enterText(find.byKey(const Key('signin-setup-password')), 'wrong');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(find.text('Administrator credentials were not accepted.'), findsOneWidget);
      expect(calls.where((c) => c.contains('shop_signin_email')), isEmpty, reason: 'nothing sent on a wrong password');
      await tester.enterText(find.byKey(const Key('signin-setup-password')), 'right');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(calls, contains('POST shop_signin_email_start'));
      expect(bodies.last, {'email': 'owner@shop.test', 'user_id': 'admin-1', 'password': 'right'});
      expect(find.byKey(const Key('signin-setup-sent')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('signin-setup-code')), '123456');
      await tester.tap(find.byKey(const Key('signin-setup-continue')));
      await _settle(tester);
      expect(calls, contains('POST shop_signin_email_confirm'));
      expect(bodies.last, {'email': 'owner@shop.test', 'code': '123456'});
      expect(find.byKey(const Key('signin-setup-code')), findsNothing, reason: 'the dialog closed');
      expect(find.text('On - sign in with owner@shop.test'), findsOneWidget);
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

    testWidgets('turned off: the email is kept and it can be turned on again', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': 'owner@shop.test', 'email_confirmed': true});
      await open(tester);
      expect(find.text('Off (the email owner@shop.test is kept)'), findsOneWidget);
      expect(find.byKey(const Key('shop-signin-switch-on')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('shop-signin-switch-on')));
      await tester.tap(find.byKey(const Key('shop-signin-switch-on')));
      await _settle(tester);
      expect(bodies.last, {'enabled': true});
      await close(tester);
    });
  });

  group('the dashboard card', () {
    late ProviderContainer container;
    late http.Response Function() statusAnswer;
    late int asked;

    Future<void> open(WidgetTester tester, {bool admin = true}) async {
      installFakeSecureStorage();
      asked = 0;
      container = ProviderContainer(overrides: [
        sessionProvider.overrideWith(admin ? _Admin.new : _Cashier.new),
        clockProvider.overrideWithValue(FixedClock(DateTime.utc(2027, 1, 2, 9))),
        platformOnboardingGatewayProvider.overrideWith((ref) => PlatformOnboardingGateway(MockClient((request) async {
          asked++;
          return statusAnswer();
        }))),
      ]);
      await container.read(paystackCredentialsServiceProvider).save(_credentials);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ShopSigninEmailBanner()))),
      ));
      await _settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    }

    testWidgets('no email yet: asks the administrator, offering the purchase email; Later hides it for a day', (tester) async {
      statusAnswer = () => _json({'success': true, 'enabled': false, 'email': null, 'needs_email': true, 'suggested_email': 'paid@shop.test'});
      await open(tester);
      expect(find.byKey(const Key('shop-signin-email-banner')), findsOneWidget);
      expect(find.textContaining('paid@shop.test'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shop-signin-email-later')));
      await _settle(tester);
      expect(find.byKey(const Key('shop-signin-email-banner')), findsNothing);
      expect(await container.read(shopSigninServiceProvider).emailCardPutOff(), isTrue);
      await close(tester);
    });

    testWidgets('already on (or the shop paid and it switched on by itself): no card', (tester) async {
      statusAnswer = () => _json({'success': true, 'enabled': true, 'email': 'paid@shop.test', 'email_confirmed': true});
      await open(tester);
      expect(find.byKey(const Key('shop-signin-email-banner')), findsNothing);
      expect(asked, 1, reason: 'the main device asked (which is what switches a paid shop on)');
      await close(tester);
    });

    testWidgets('a till that is not the main device, or a cashier: no card', (tester) async {
      statusAnswer = () => _json({'success': false, 'message': 'Only the shop\'s main device can turn on signing in from new devices.'}, 403);
      await open(tester);
      expect(find.byKey(const Key('shop-signin-email-banner')), findsNothing);
      await close(tester);
      statusAnswer = () => _json({'success': true, 'enabled': false, 'needs_email': true});
      await open(tester, admin: false);
      expect(find.byKey(const Key('shop-signin-email-banner')), findsNothing);
      expect(asked, 0, reason: 'a cashier: the server is not even asked');
      await close(tester);
    });
  });

  group('the join screen', () {
    late AppDatabase db;
    late ProviderContainer container;
    late List<String> calls;
    late List<Map<String, dynamic>> bodies;
    late http.Response Function() joinAnswer;

    Future<void> open(WidgetTester tester) async {
      installFakeSecureStorage();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      calls = [];
      bodies = [];
      joinAnswer = () => _json({'success': false, 'message': 'The email or code is wrong.'}, 422);
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        final action = request.url.queryParameters['action'] ?? '';
        calls.add(action);
        if (request.method == 'POST' && request.body.isNotEmpty) bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        switch (action) {
          case 'register_device':
            return _json({'success': true, 'api_key': 'new-key', 'shop_id': 90, 'client_id': 7}, 201);
          case 'shop_signin_code':
            return _json({'success': true, 'minutes': 15, 'message': 'If this email is set up for signing in, a code has been sent to it.'});
          case 'client_status': // the join never happened: still the owner of the shop it registered into
            return _json({'success': true, 'shop_id': 90, 'client_id': 7, 'is_owner': true, 'status': 'active', 'device_label': 'Counter 2'});
          case 'shop_signin_join':
            return joinAnswer();
        }
        return _json({'success': false, 'message': 'not in this test'}, 404);
      }));
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        currentPaymentCredentialsProvider.overrideWith((ref) async => const PaystackCredentials(
              baseUrl: '',
              apiKey: '',
              currency: 'KES',
              defaultEmail: '',
            )),
        syncNoticeProvider.overrideWith((ref) async => null),
        platformOnboardingGatewayProvider.overrideWithValue(gateway),
        // The sync service asks the same server whether a failed join happened (it did not: it undoes it).
        syncServiceProvider.overrideWith((ref) => SyncService(
              ref.watch(appDatabaseProvider),
              ref.watch(syncMetadataProvider),
              ref.watch(platformSyncGatewayProvider),
              ref.watch(paystackCredentialsServiceProvider),
              onboarding: gateway,
              canSync: () async => false,
            )),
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

    testWidgets('offers signing in with the shop\'s email next to the invite code: first the email, then the code', (tester) async {
      await open(tester);
      expect(find.text('Sign in with the shop\'s email'), findsOneWidget);
      expect(find.byKey(const Key('signin-email')), findsOneWidget);
      expect(find.byKey(const Key('signin-send-code')), findsOneWidget);
      expect(find.byKey(const Key('signin-code')), findsNothing, reason: 'no code field before a code is sent');
      expect(find.text('Or use an invite code from the main device'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a bad email is caught before anything is sent', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField).first, 'Counter 2');
      await tester.enterText(find.byKey(const Key('signin-email')), 'not an email');
      await tester.ensureVisible(find.byKey(const Key('signin-send-code')));
      await tester.tap(find.byKey(const Key('signin-send-code')));
      await _settle(tester);
      expect(find.text('Enter the shop\'s email (the one it signs in with).'), findsOneWidget);
      expect(calls.where((c) => c != 'registration_lookup'), isEmpty, reason: 'no registration, no code');
      await close(tester);
    });

    testWidgets('the code is emailed; a code that is not 6 digits is caught; "the authenticator too" shows its field',
        (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField).first, 'Counter 2');
      await tester.enterText(find.byKey(const Key('signin-email')), 'owner@shop.test');
      await tester.ensureVisible(find.byKey(const Key('signin-send-code')));
      await tester.tap(find.byKey(const Key('signin-send-code')));
      await _settle(tester);
      calls.remove('registration_lookup'); // the screen's own look-up when it opens
      expect(calls, ['register_device', 'shop_signin_code']);
      expect(bodies.last, {'email': 'owner@shop.test'});
      expect(find.text('If this email is set up for signing in, a code has been sent to it.'), findsOneWidget);
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).hideCurrentSnackBar(); // messages queue
      await _settle(tester);
      expect(find.byKey(const Key('signin-code')), findsOneWidget);
      expect(find.byKey(const Key('signin-authenticator')), findsNothing);
      await tester.enterText(find.byKey(const Key('signin-code')), '12345');
      await tester.ensureVisible(find.byKey(const Key('signin-join')));
      await tester.tap(find.byKey(const Key('signin-join')));
      await _settle(tester);
      expect(find.text('Enter the 6-digit code from the email.'), findsOneWidget);
      expect(calls, ['register_device', 'shop_signin_code'], reason: 'nothing sent for a short code');
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).hideCurrentSnackBar();
      await _settle(tester);
      joinAnswer = () => _json({
            'success': false,
            'reason': 'authenticator_required',
            'message': 'Now enter the code from the shop administrator\'s authenticator app.',
          }, 422);
      await tester.enterText(find.byKey(const Key('signin-code')), '123456');
      await tester.tap(find.byKey(const Key('signin-join')));
      await _settle(tester);
      expect(calls, contains('shop_signin_join'));
      final join = bodies.lastWhere((b) => b.containsKey('email_code'));
      expect(join, {'email': 'owner@shop.test', 'email_code': '123456'});
      for (final w in tester.widgetList<Text>(find.byType(Text))) { debugPrint('DEBUG text: ${w.data}'); }
      expect(find.byKey(const Key('signin-authenticator')), findsOneWidget, reason: 'the authenticator field appears');
      expect(find.text('Now enter the code from the shop administrator\'s authenticator app.'), findsOneWidget);
      expect(await tester.runAsync(() => container.read(syncServiceProvider).needsInitialPull), isFalse,
          reason: 'the join that did not happen was undone, so the form stays');
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).hideCurrentSnackBar();
      await _settle(tester);
      // Without the authenticator code nothing is sent; with it the emailed code goes again with it.
      final joins = calls.where((c) => c == 'shop_signin_join').length;
      await tester.ensureVisible(find.byKey(const Key('signin-join')));
      await tester.tap(find.byKey(const Key('signin-join')));
      await _settle(tester);
      expect(find.text('Enter the 6-digit code from the shop administrator\'s authenticator app.'), findsOneWidget);
      expect(calls.where((c) => c == 'shop_signin_join').length, joins);
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).hideCurrentSnackBar();
      await _settle(tester);
      joinAnswer = () => _json({'success': false, 'message': 'The email or code is wrong.'}, 422);
      await tester.enterText(find.byKey(const Key('signin-authenticator')), '654321');
      await tester.tap(find.byKey(const Key('signin-join')));
      await _settle(tester);
      expect(bodies.lastWhere((b) => b.containsKey('email_code')), {'email': 'owner@shop.test', 'email_code': '123456', 'code': '654321'});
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

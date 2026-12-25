import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, User;
import 'package:nexapos_mobile/data/payments/platform_onboarding_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/settings/device_sync_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/sync_health_banner.dart';

import '../../support/fake_secure_storage.dart';

/// The owner dashboard code (owner, 2026-12-25): "I generate a code only once then the user on dashboard can use it to
/// link the shop and the code never expires but it used only once". Made in Sync & Invites on the main device.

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

http.Response _json(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  group('the gateway', () {
    test('makeDashboardCode posts with the device key and reads the code', () async {
      late http.Request seen;
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        seen = request;
        return _json({'success': true, 'code': 'ABCD2345', 'made_at': '2026-12-25 10:15:21'});
      }));
      final made = await gateway.makeDashboardCode(baseUrl: 'https://sync.example.test/index.php', apiKey: 'k1');
      expect(seen.method, 'POST');
      expect(seen.url.queryParameters['action'], 'dashboard_link_code');
      expect(seen.headers['Authorization'], 'Bearer k1');
      expect(made.code, 'ABCD2345');
      expect(made.madeAt, '2026-12-25 10:15:21');
    });

    test('dashboardCodeStatus reads whether a code is waiting, never a code', () async {
      final gateway = PlatformOnboardingGateway(MockClient((request) async {
        expect(request.method, 'GET');
        return _json({'success': true, 'waiting': true, 'made_at': '2026-12-25 10:15:21', 'last_used_at': null});
      }));
      final status = await gateway.dashboardCodeStatus(baseUrl: 'https://sync.example.test/index.php', apiKey: 'k1');
      expect(status.waiting, isTrue);
      expect(status.madeAt, '2026-12-25 10:15:21');
      expect(status.lastUsedAt, '');
    });

    test('a refusal carries the server\'s words', () async {
      final gateway = PlatformOnboardingGateway(MockClient((request) async =>
          _json({'success': false, 'message': 'Only the shop\'s main device can make the owner dashboard code.'}, 403)));
      expect(
        () => gateway.makeDashboardCode(baseUrl: 'https://sync.example.test/index.php', apiKey: 'k1'),
        throwsA(predicate((e) => e.toString().contains('main device'))),
      );
    });
  });

  group('Sync & Invites', () {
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
        currentPaymentCredentialsProvider.overrideWith(
          (ref) async => const PaystackCredentials(
            baseUrl: 'https://sync.example.test/index.php',
            apiKey: 'test-key',
            currency: 'KES',
            defaultEmail: '',
          ),
        ),
        syncNoticeProvider.overrideWith((ref) async => null),
        platformOnboardingGatewayProvider.overrideWith((ref) => PlatformOnboardingGateway(MockClient((request) async {
          final action = request.url.queryParameters['action'] ?? '';
          calls.add('${request.method} $action');
          if (action == 'dashboard_link_code') {
            return request.method == 'GET'
                ? statusAnswer()
                : _json({'success': true, 'code': 'ABCD2345', 'made_at': '2026-12-25 10:15:21'});
          }
          return _json({'success': false, 'message': 'not in this test'}, 404);
        }))),
      ]);
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: DeviceSyncScreen()),
      ));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> tapMake(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('make-dashboard-code')));
      await tester.tap(find.byKey(const Key('make-dashboard-code')));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    }

    testWidgets('the card explains the code: once, never expires', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'waiting': false, 'made_at': null, 'last_used_at': null});
      await open(tester);
      expect(find.text('Owner dashboard code'), findsOneWidget);
      expect(find.textContaining('never expires and works only once'), findsOneWidget);
      expect(find.text('Make dashboard code'), findsOneWidget);
      expect(calls.where((c) => c.contains('dashboard_link_code')), isEmpty, reason: 'nothing is asked until the button');
      await close(tester);
    });

    testWidgets('a till that is not the main device hears so, before any password', (tester) async {
      build();
      statusAnswer = () =>
          _json({'success': false, 'message': 'Only the shop\'s main device can make the owner dashboard code.'}, 403);
      await open(tester);
      await tapMake(tester);
      expect(find.textContaining('main device can make the owner dashboard code'), findsOneWidget);
      expect(find.text('Make owner dashboard code'), findsNothing, reason: 'no approval dialog');
      expect(calls.contains('POST dashboard_link_code'), isFalse);
      await close(tester);
    });

    testWidgets('an unused code is not cancelled without asking', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'waiting': true, 'made_at': '2026-12-24 09:00:00', 'last_used_at': null});
      await open(tester);
      await tapMake(tester);
      expect(find.text('Make a new code?'), findsOneWidget);
      expect(find.textContaining('the old one will stop working'), findsOneWidget);
      await tester.tap(find.text('Keep the old code'));
      await tester.pumpAndSettle();
      expect(find.text('Make owner dashboard code'), findsNothing);
      expect(calls.contains('POST dashboard_link_code'), isFalse);
      await close(tester);
    });

    testWidgets('making a code asks the administrator first; cancelling makes none', (tester) async {
      build();
      statusAnswer = () => _json({'success': true, 'waiting': true, 'made_at': '2026-12-24 09:00:00', 'last_used_at': null});
      await open(tester);
      await tapMake(tester);
      await tester.tap(find.byKey(const Key('dashboard-code-replace')));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.text('Make owner dashboard code'), findsOneWidget, reason: 'the approval dialog');
      expect(calls.contains('POST dashboard_link_code'), isFalse, reason: 'no code before approval');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls.contains('POST dashboard_link_code'), isFalse);
      expect(find.byKey(const Key('dashboard-code-value')), findsNothing);
      await close(tester);
    });
  });
}

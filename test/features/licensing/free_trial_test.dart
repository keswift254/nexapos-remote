import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/secure_storage_provider.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/licensing/license_gateway.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, User;
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/repositories/product_repository.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/trial_device_fingerprint.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/licensing/activation_screen.dart';
import 'package:nexapos_mobile/features/licensing/free_trial.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';
import 'package:nexapos_mobile/features/settings/device_sync_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/sync_health_banner.dart';

import '../../support/fake_secure_storage.dart';

/// The free trial on screen (owner, 2026-12-04): offered once on the activation screen, then a banner with the time
/// left and the plans, and M-Pesa prompt and till locked at checkout.

class _FakeFingerprint implements TrialDeviceFingerprint {
  const _FakeFingerprint();

  @override
  Future<String?> machineKey() async => 'cd' * 32;

  @override
  String get platform => 'windows';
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
    name: 'Cashier',
    username: 'cashier',
    passwordHash: '',
    status: 'active',
  );
}

class _NoProducts implements ProductRepository {
  const _NoProducts();

  @override
  Future<Product?> findByBarcode(String barcode) async => null;

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName} was not expected');
}

http.Response _json(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late List<String> actions;
  late http.Response Function() startTrialAnswer;

  ProviderContainer build({List overrides = const []}) {
    installFakeSecureStorage();
    db = AppDatabase(NativeDatabase.memory());
    actions = [];
    container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWith((ref) => db),
      clockProvider.overrideWith((ref) => FixedClock(DateTime.utc(2026, 12, 4, 9))),
      trialDeviceFingerprintProvider.overrideWithValue(const _FakeFingerprint()),
      licenseGatewayProvider.overrideWith((ref) => LicenseGateway(MockClient((request) async {
        final action = request.url.queryParameters['action'] ?? '';
        actions.add(action);
        return switch (action) {
          'start_trial' => startTrialAnswer(),
          'plans' => _json({
              'success': true,
              'purchasing_enabled': true,
              'plans': [
                {'id': 'm1', 'label': '1 month', 'months': 1, 'amount_kes': 1500},
                {'id': 'm12', 'label': '12 months', 'months': 12, 'amount_kes': 15000},
              ],
            }),
          'activate' => _json({'success': true, 'activation_token': 'p' * 64, 'valid_until': '2027-03-04 12:00:00'}),
          _ => _json({'success': false, 'message': 'not in this test'}, 404),
        };
      }))),
      ...overrides,
    ]);
    return container;
  }

  setUp(() {
    startTrialAnswer = () => _json({
          'success': true,
          'activation_token': 't' * 64,
          'valid_until': '2026-12-04 12:00:00',
          'trial': true,
          'trial_hours': 3,
          'resumed': false,
        });
  });

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await db.close();
  }

  Future<void> startTrial(WidgetTester tester) async {
    final result = await tester.runAsync(() => container.read(licenseServiceProvider).startTrial());
    expect(result!.when(ok: (_) => 'ok', failure: (m) => m), 'ok');
  }

  group('the activation screen', () {
    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ActivationScreen()),
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    testWidgets('a new device is offered the trial; it asks first, then starts it', (tester) async {
      build();
      await open(tester);

      expect(find.byKey(const Key('free-trial-offer')), findsOneWidget);
      expect(find.text('New to NexaPOS? Try it free for 3 hours'), findsOneWidget);
      expect(find.text('Once per device. Cash sales only, on this one device.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('free-trial-start')));
      await tester.pumpAndSettle();
      expect(find.text('Start your free trial?'), findsOneWidget);
      expect(find.textContaining('cannot be paused'), findsOneWidget);
      expect(find.textContaining('Cash sales only'), findsWidgets);

      // Cancel: nothing is asked of the license server.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(actions, isNot(contains('start_trial')));

      await tester.tap(find.byKey(const Key('free-trial-start')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('free-trial-confirm')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      expect(actions.where((a) => a == 'start_trial'), hasLength(1));
      final service = container.read(licenseServiceProvider);
      expect(await tester.runAsync(service.isOnTrial), isTrue);
      expect(await tester.runAsync(service.hasValidCachedLicense), isTrue);
      expect(find.byKey(const Key('free-trial-error')), findsNothing);
      await close(tester);
    });

    testWidgets("the license server's refusal is shown in its words", (tester) async {
      build();
      startTrialAnswer = () => _json({
            'success': false,
            'reason': 'trial_used',
            'message': 'This phone or computer has already used its free trial. Buy a license to keep using NexaPOS.',
          }, 409);
      await open(tester);

      await tester.tap(find.byKey(const Key('free-trial-start')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('free-trial-confirm')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('free-trial-error')), findsOneWidget);
      expect(find.text('This phone or computer has already used its free trial. Buy a license to keep using NexaPOS.'),
          findsOneWidget);
      expect(await tester.runAsync(container.read(licenseServiceProvider).isOnTrial), isFalse);
      await close(tester);
    });

    testWidgets('after the trial: "Your free trial has ended", and no second offer', (tester) async {
      build();
      final storage = container.read(secureStorageProvider);
      await tester.runAsync(() async {
        await storage.write(key: 'nexapos.license.trialUsed', value: '1');
        await storage.write(
          key: 'nexapos.license.lastEnd',
          value: jsonEncode(const LicenseEnd(reason: LicenseEndReason.trialEnded).toJson()),
        );
      });
      await open(tester);

      expect(find.text('Your free trial has ended'), findsOneWidget);
      expect(find.textContaining('Everything you entered is still here'), findsOneWidget);
      expect(find.byKey(const Key('free-trial-offer')), findsNothing);
      // The way on is right there.
      expect(find.text('Choose a plan'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a device whose license expired is not offered the trial', (tester) async {
      build();
      await tester.runAsync(() => container.read(secureStorageProvider).write(
            key: 'nexapos.license.lastEnd',
            value: jsonEncode(const LicenseEnd(reason: LicenseEndReason.expired).toJson()),
          ));
      await open(tester);

      expect(find.text('Your license has expired'), findsOneWidget);
      expect(find.byKey(const Key('free-trial-offer')), findsNothing);
      await close(tester);
    });
  });

  group('the dashboard banner', () {
    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: FreeTrialBanner()))),
      ));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('nothing at all for a device that is not on its trial', (tester) async {
      build(overrides: [sessionProvider.overrideWith(_Admin.new)]);
      await open(tester);

      expect(find.byKey(const Key('free-trial-banner')), findsNothing);
      await close(tester);
    });

    testWidgets('the owner sees the time left, the limits and the plans; the plans fold away and back', (tester) async {
      build(overrides: [sessionProvider.overrideWith(_Admin.new)]);
      await startTrial(tester);
      await open(tester);

      expect(find.byKey(const Key('free-trial-banner')), findsOneWidget);
      expect(find.text('Free trial: 3 h left'), findsOneWidget);
      expect(find.textContaining('works on this one device and takes cash only'), findsOneWidget);
      expect(find.text('Choose a plan'), findsOneWidget);
      expect(find.byKey(const Key('pay-m1')), findsOneWidget);
      expect(find.byKey(const Key('pay-m12')), findsOneWidget);

      await tester.tap(find.byKey(const Key('free-trial-hide-plans')));
      await tester.pumpAndSettle();
      expect(find.text('Choose a plan'), findsNothing);
      expect(find.byKey(const Key('free-trial-show-plans')), findsOneWidget);

      await tester.tap(find.byKey(const Key('free-trial-show-plans')));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('pay-m1')), findsOneWidget);
      await close(tester);
    });

    testWidgets('a cashier sees the time left and is told to ask the owner - no plans', (tester) async {
      build(overrides: [sessionProvider.overrideWith(_Cashier.new)]);
      await startTrial(tester);
      await open(tester);

      expect(find.text('Free trial: 3 h left'), findsOneWidget);
      expect(find.text('Ask the shop owner to buy a license.'), findsOneWidget);
      expect(find.text('Choose a plan'), findsNothing);
      await close(tester);
    });

    testWidgets('buying a license takes the banner away at once', (tester) async {
      build(overrides: [sessionProvider.overrideWith(_Admin.new)]);
      await startTrial(tester);
      await open(tester);
      expect(find.byKey(const Key('free-trial-banner')), findsOneWidget);

      await tester.runAsync(() => container.read(licenseServiceProvider).activate('PAID1'));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }

      expect(find.byKey(const Key('free-trial-banner')), findsNothing);
      await close(tester);
    });

    test('the time left reads in hours and minutes, rounded up', () {
      expect(describeFreeTrialLeft(const Duration(hours: 3)), '3 h left');
      expect(describeFreeTrialLeft(const Duration(hours: 2, minutes: 40, seconds: 1)), '2 h 41 min left');
      expect(describeFreeTrialLeft(const Duration(minutes: 59, seconds: 30)), '1 h left');
      expect(describeFreeTrialLeft(const Duration(minutes: 4)), '4 min left');
      expect(describeFreeTrialLeft(const Duration(seconds: 20)), '1 min left');
      expect(describeFreeTrialLeft(Duration.zero), 'Your free trial has ended');
    });
  });

  group('checkout during the trial', () {
    Future<void> openCart(WidgetTester tester, {String method = 'cash'}) async {
      tester.view.physicalSize = const Size(1200, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      container.read(cartProvider.notifier).addManualItem(name: 'Loose sugar', quantity: 2, price: const Money(5000));
      container.read(cartProvider.notifier).setPaymentMethod(method);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: CartScreen()),
      ));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }
    }

    List cartOverrides() => [
          sessionProvider.overrideWith(_Cashier.new),
          allProductsProvider.overrideWith((ref) async => []),
          productRepositoryProvider.overrideWithValue(const _NoProducts()),
        ];

    testWidgets('M-Pesa prompt and till are shown locked, cash stays, and the note says why', (tester) async {
      build(overrides: cartOverrides());
      await startTrial(tester);
      await openCart(tester);

      expect(find.byKey(const Key('payment-locked-paystack')), findsOneWidget);
      expect(find.byKey(const Key('payment-locked-mpesa_manual')), findsOneWidget);
      expect(find.byKey(const Key('free-trial-lock-note')), findsOneWidget);
      expect(find.text(freeTrialCashOnlyMessage), findsOneWidget);

      await tester.tap(find.byKey(const Key('payment-locked-paystack')));
      await tester.pumpAndSettle();
      expect(container.read(cartProvider).paymentMethod, 'cash');
      expect(find.byKey(const Key('mpesa-phone')), findsNothing);
      expect(find.text('Complete Sale'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a cart that was set to the M-Pesa prompt is put back to cash', (tester) async {
      build(overrides: cartOverrides());
      await startTrial(tester);
      await openCart(tester, method: 'paystack');

      expect(container.read(cartProvider).paymentMethod, 'cash');
      expect(find.byKey(const Key('mpesa-phone')), findsNothing);
      await close(tester);
    });

    testWidgets('cash short of the total: no prompt or till for the rest, and the sale waits for enough cash',
        (tester) async {
      build(overrides: cartOverrides());
      await startTrial(tester);
      await openCart(tester);

      await tester.enterText(find.widgetWithText(TextField, 'Cash received (optional)'), '50');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('free-trial-cash-short')), findsOneWidget);
      expect(find.byKey(const Key('rest-prompt')), findsNothing);
      expect(find.byKey(const Key('rest-till')), findsNothing);
      final complete = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Complete Sale'));
      expect(complete.onPressed, isNull);
      await close(tester);
    });

    testWidgets('without a trial nothing is locked', (tester) async {
      build(overrides: cartOverrides());
      await openCart(tester);

      expect(find.byKey(const Key('payment-locked-paystack')), findsNothing);
      expect(find.byKey(const Key('free-trial-lock-note')), findsNothing);
      await tester.tap(find.widgetWithText(ChoiceChip, 'M-Pesa Prompt'));
      await tester.pumpAndSettle();
      expect(container.read(cartProvider).paymentMethod, 'paystack');
      await close(tester);
    });
  });

  group('Sync & Invites during the trial', () {
    Future<void> openSync(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2600);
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

    List syncOverrides() => [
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
        ];

    testWidgets('no invite code: the button is off and the note says the trial is for this one device', (tester) async {
      build(overrides: syncOverrides());
      await startTrial(tester);
      await openSync(tester);

      final button = tester.widget<OutlinedButton>(find.byKey(const Key('generate-invite')));
      expect(button.onPressed, isNull);
      expect(find.text(freeTrialOneDeviceMessage), findsOneWidget);
      await close(tester);
    });

    testWidgets('with a license the invite button works as before', (tester) async {
      build(overrides: syncOverrides());
      await tester.runAsync(() => container.read(licenseServiceProvider).activate('PAID1'));
      await openSync(tester);

      final button = tester.widget<OutlinedButton>(find.byKey(const Key('generate-invite')));
      expect(button.onPressed, isNotNull);
      expect(find.text(freeTrialOneDeviceMessage), findsNothing);
      await close(tester);
    });
  });
}

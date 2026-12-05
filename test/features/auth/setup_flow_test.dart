import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nexapos_mobile/app.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/services/clock_health_service.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/region_settings_service.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart' show currentPaymentCredentialsProvider;

import '../../support/fake_secure_storage.dart';

const _testCredentials =
    PaystackCredentials(baseUrl: 'https://test.example/index.php', apiKey: 'test-api-key', currency: 'KES', defaultEmail: '');

void main() {
  testWidgets(
      'completing the setup wizard creates the admin, logs in, and lands on the dashboard',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            final db = AppDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          // Setup/login is what this test exercises - licensing is covered
          // separately by activation_flow_test.dart.
          hasCachedLicenseProvider.overrideWith((ref) async => true),
          currentPaymentCredentialsProvider.overrideWith((ref) async => _testCredentials),
        ],
        child: const NexaPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Set up NexaPOS'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Your name'), 'Felix Owner');
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'felix');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'secret123');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), 'secret123');

    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.tap(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.pumpAndSettle();

    // Setup wizard is gone, we landed on the dashboard, logged in as the
    // admin we just created - proving create -> bcrypt hash -> DB write
    // -> auto-login -> secure-storage persist -> router redirect all
    // work together, not just in isolation.
    expect(find.text('Set up NexaPOS'), findsNothing);
    expect(find.text('Felix Owner'), findsOneWidget);

    // Logging out should bounce back to the login screen, not setup -
    // the admin now exists, so setup must never show again.
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Set up NexaPOS'), findsNothing);

    // And logging back in with the account we just created should work.
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'felix');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'secret123');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Felix Owner'), findsOneWidget);
  });

  testWidgets("setup asks for the shop's region, suggests it from the device, and remembers what was confirmed",
      (tester) async {
    installFakeSecureStorage();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            final db = AppDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          hasCachedLicenseProvider.overrideWith((ref) async => true),
          currentPaymentCredentialsProvider.overrideWith((ref) async => _testCredentials),
          // A device set to India time.
          deviceUtcOffsetProvider.overrideWithValue(() => const Duration(hours: 5, minutes: 30)),
        ],
        child: const NexaPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("Your shop's region"), findsOneWidget);
    expect(find.text('India'), findsOneWidget, reason: "suggested from the device's own time zone");
    expect(find.text('India Standard Time (UTC+05:30)'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Your name'), 'Asha Owner');
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'asha');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'secret123');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), 'secret123');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.tap(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.pumpAndSettle();

    expect(find.text('Set up NexaPOS'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(NexaPosApp)));
    final saved = await tester.runAsync(() => container.read(regionSettingsServiceProvider).load());
    expect(saved!.region.code, 'IN');
    expect(saved.zone.windowsId, 'India Standard Time');
  });

  testWidgets('wrong password on an existing account is rejected with a clear message',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            final db = AppDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          hasCachedLicenseProvider.overrideWith((ref) async => true),
          currentPaymentCredentialsProvider.overrideWith((ref) async => _testCredentials),
        ],
        child: const NexaPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextFormField, 'Your name'), 'Admin');
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'admin');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'correcthorse');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), 'correcthorse');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.tap(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'admin');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'wrongpassword');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(find.text('Incorrect username or password.'), findsOneWidget);
    expect(find.text('Admin'), findsNothing);
  });

  // Security review 2026-11-26, finding 4, and the owner's choice (2026-12-04): whoever sets a sign-in chooses a PIN
  // (4-8 digits) or a password (8+ characters with a letter); the obvious ones are refused with the reason, and nothing
  // is created until the sign-in is acceptable.
  testWidgets('the set-up screen offers a PIN or a password and refuses the obvious ones with the reason', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            final db = AppDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          hasCachedLicenseProvider.overrideWith((ref) async => true),
          currentPaymentCredentialsProvider.overrideWith((ref) async => _testCredentials),
        ],
        child: const NexaPosApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Your name'), 'Wanjiku');
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'wanjiku');
    Future<void> trySecret(String field, String confirm, String secret) async {
      await tester.enterText(find.widgetWithText(TextFormField, field), secret);
      await tester.enterText(find.widgetWithText(TextFormField, confirm), secret);
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Create admin account'));
      await tester.tap(find.widgetWithText(FilledButton, 'Create admin account'));
      await tester.pumpAndSettle();
    }

    // A password (the default).
    await trySecret('Password', 'Confirm password', 'short1');
    expect(find.text('A password must be at least 8 characters.'), findsOneWidget);
    await trySecret('Password', 'Confirm password', '12345678');
    expect(find.text('A password needs at least one letter. For numbers only, choose PIN.'), findsOneWidget);
    await trySecret('Password', 'Confirm password', 'wanjiku2026');
    expect(find.text('The password cannot contain the username.'), findsOneWidget);

    // A PIN instead: the field takes digits only, at most 8.
    await tester.tap(find.text('PIN'));
    await tester.pumpAndSettle();
    await trySecret('PIN', 'Confirm PIN', '1234');
    expect(find.text('That PIN is too easy to guess (like 1234 or 0000). Choose another.'), findsOneWidget);
    await trySecret('PIN', 'Confirm PIN', '258');
    expect(find.text('A PIN must be 4 to 8 digits.'), findsOneWidget);
    expect(find.text('Set up NexaPOS'), findsOneWidget, reason: 'no account may be created with a refused sign-in');

    await trySecret('PIN', 'Confirm PIN', '2580');
    expect(find.text('Set up NexaPOS'), findsNothing);

    // The owner signs back in with the PIN.
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'wanjiku');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), '2580');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Incorrect username or password.'), findsNothing);
    expect(find.byIcon(Icons.logout), findsOneWidget, reason: 'signed in with the PIN');
  });
}

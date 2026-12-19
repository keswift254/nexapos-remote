import 'support/fake_secure_storage.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:nexapos_mobile/app.dart';
import 'package:nexapos_mobile/core/glass_theme.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/app_lock_settings.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart'
    show currentPaymentCredentialsProvider;

const _testCredentials = PaystackCredentials(
  baseUrl: 'https://test.example/index.php',
  apiKey: 'test-api-key',
  currency: 'KES',
  defaultEmail: '',
);

class _TestLockSettings extends AppLockSettings {
  @override
  int build() => 30;
}

/// 2.1.12 drew the glass page background in the theme's page transitions, but go_router builds its pages without
/// them - so in the real app no screen had the background, the see-through cards and fields sat on the window's black
/// and nothing was readable (owner's screenshots, 2026-12-19). The background is now painted once behind every screen.
void main() {
  setUp(installFakeSecureStorage);

  testWidgets('every screen of the real app sits on the glass background', (tester) async {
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
          clockProvider.overrideWith((ref) => FixedClock(DateTime.utc(2026, 1, 1, 12))),
          appLockSettingsProvider.overrideWith(_TestLockSettings.new),
        ],
        child: const NexaPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    void expectGlassBehindScreen(String where) {
      final scaffold = find.byType(Scaffold).first;
      expect(Theme.of(tester.element(scaffold)).scaffoldBackgroundColor.a, 0, reason: 'screens are see-through');
      expect(find.ancestor(of: scaffold, matching: find.byType(GlassBackground)), findsWidgets,
          reason: '$where: a see-through screen needs the glass background behind it');
    }

    expectGlassBehindScreen('setup');

    await tester.enterText(find.widgetWithText(TextFormField, 'Your name'), 'Felix Owner');
    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'felix');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'secret123');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), 'secret123');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.tap(find.widgetWithText(FilledButton, 'Create admin account'));
    await tester.pumpAndSettle();
    expect(find.text('Felix Owner'), findsOneWidget);
    expectGlassBehindScreen('dashboard');

    GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/business-settings');
    await tester.pumpAndSettle();
    expect(find.text('Business, Receipts & Themes'), findsOneWidget);
    expectGlassBehindScreen('a screen opened on top');
  });
}

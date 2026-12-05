import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' show AppDatabase;
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/reports_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/sync_health_notice.dart';
import 'package:nexapos_mobile/features/dashboard/dashboard_screen.dart';
import 'package:nexapos_mobile/features/settings/device_sync_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';
import 'package:nexapos_mobile/features/settings/sync_health_banner.dart';

import '../../support/fake_secure_storage.dart';

/// The owner (2026-12-04): the "data is waiting to be uploaded" warning should not
/// show on the dashboard - a device that was offline uploads by itself once it is
/// back, so it is not urgent. It lives on Sync & Invites instead.
class _Session extends SessionNotifier {
  @override
  User? build() => const User(
    id: 'admin-1',
    role: UserRole.admin,
    name: 'Admin',
    username: 'admin',
    passwordHash: '',
    status: 'active',
  );
}

const _waiting = SyncNotice(
  SyncNoticeKind.notUploading,
  'Your data is not reaching the cloud',
  'The last upload was 3 days ago. 40 changes are waiting. Check this device\'s internet connection.',
);

const _refused = SyncNotice(
  SyncNoticeKind.rowsRefused,
  '3 records still to be uploaded',
  'The shop server has not accepted them yet. Tap for details.',
);

DashboardData _dashboardData() => DashboardData(
  today: const DailyStats(
    salesTotal: Money(12000),
    salesCount: 3,
    expensesTotal: Money(2000),
    grossProfit: Money(7000),
    netProfit: Money(5000),
  ),
  salesChange: const PercentChange(percent: 20, direction: 'up'),
  netProfitChange: const PercentChange(percent: 10, direction: 'up'),
  last7Days: [
    DailyPoint(
      date: DateTime(2026, 12, 4),
      salesTotal: const Money(12000),
      expensesTotal: const Money(2000),
      netProfit: const Money(5000),
    ),
  ],
  lowStockCount: 0,
  stockValue: const Money(30000),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bannerKey = Key('sync-health-banner');

  for (final notice in [_waiting, _refused]) {
    testWidgets('the dashboard says nothing about uploads (${notice.kind.name})', (tester) async {
      tester.view.physicalSize = const Size(1280, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWith(_Session.new),
            dashboardDataProvider.overrideWith((ref) async => _dashboardData()),
            syncNoticeProvider.overrideWith((ref) async => notice),
          ],
          child: const MaterialApp(home: DashboardScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(bannerKey), findsNothing);
      expect(find.text(notice.title), findsNothing);
      expect(find.textContaining('waiting'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  group('Sync & Invites', () {
    late AppDatabase db;
    setUp(() {
      installFakeSecureStorage();
      db = AppDatabase(NativeDatabase.memory());
    });
    tearDown(() => db.close());

    Future<void> openSyncScreen(WidgetTester tester, SyncNotice? notice) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sessionProvider.overrideWith(_Session.new),
            currentPaymentCredentialsProvider.overrideWith(
              (ref) async => const PaystackCredentials(
                baseUrl: 'https://sync.example.test/index.php',
                apiKey: 'test-key',
                currency: 'KES',
                defaultEmail: '',
              ),
            ),
            syncNoticeProvider.overrideWith((ref) async => notice),
          ],
          child: const MaterialApp(home: DeviceSyncScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets('shows the note when data has been waiting', (tester) async {
      await openSyncScreen(tester, _waiting);
      expect(find.text('Sync status'), findsOneWidget);
      expect(find.byKey(bannerKey), findsOneWidget);
      expect(find.text('Your data is not reaching the cloud'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('shows nothing extra while all is well', (tester) async {
      await openSyncScreen(tester, null);
      expect(find.text('Sync status'), findsOneWidget);
      expect(find.byKey(bannerKey), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/chemist_settings.dart';
import 'package:nexapos_mobile/domain/services/reports_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/dashboard/dashboard_screen.dart';

/// Chemist features (owner, 2026-12-07): medicines expiring soon show an alert on the dashboard, and how many on the
/// Expiring Soon button.
class _Session extends SessionNotifier {
  _Session(this.role);
  final UserRole role;
  @override
  User? build() => User(id: 'u-1', role: role, name: 'Owner', username: 'owner', passwordHash: '', status: 'active');
}

DashboardData _data() => DashboardData(
      today: const DailyStats(
        salesTotal: Money(12000),
        salesCount: 3,
        expensesTotal: Money(2000),
        grossProfit: Money(7000),
        netProfit: Money(5000),
      ),
      salesChange: const PercentChange(percent: 20, direction: 'up'),
      netProfitChange: const PercentChange(percent: 10, direction: 'up'),
      last7Days: const [],
      lowStockCount: 0,
      stockValue: const Money(30000),
    );

void main() {
  Future<void> pump(WidgetTester tester, {required ExpiryAlert? alert, UserRole role = UserRole.admin}) async {
    tester.view.physicalSize = const Size(1366, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(overrides: [
      sessionProvider.overrideWith(() => _Session(role)),
      dashboardDataProvider.overrideWith((ref) async => _data()),
      chemistSettingsProvider.overrideWith(
          (ref) => Stream.value(ChemistSettings(enabled: alert != null, expiryWarningDays: 90))),
      expiryAlertProvider.overrideWith((ref) async => alert),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: DashboardScreen())));
    await tester.pumpAndSettle();
  }

  testWidgets('medicines expiring soon: only the count on the Expiring Soon button, no banner (2.1.7)', (tester) async {
    await pump(tester, alert: const ExpiryAlert(expired: 1, expiringSoon: 4, withinDays: 90));
    expect(find.byKey(const Key('dashboard-expiry-alert')), findsNothing);
    expect(find.textContaining('Tap to see them in Expiring Soon'), findsNothing);
    expect(find.byTooltip('1 medicine has expired stock, and 4 medicines expire within 90 days.'), findsOneWidget);
    final button = tester.widget<ButtonStyleButton>(
        find.byKey(const Key('dashboard-expiring-soon')));
    final context = tester.element(find.byKey(const Key('dashboard-expiring-soon')));
    expect(button.style?.backgroundColor?.resolve({}), Theme.of(context).colorScheme.error, reason: 'red');
    final badge = tester.widget<Badge>(find.byKey(const Key('dashboard-expiring-soon-count')));
    expect(badge.isLabelVisible, isTrue);
    expect(find.descendant(of: find.byKey(const Key('dashboard-expiring-soon-count')), matching: find.text('5')),
        findsOneWidget);
  });

  testWidgets('nothing expiring: no alert, no count', (tester) async {
    await pump(tester, alert: const ExpiryAlert(expired: 0, expiringSoon: 0, withinDays: 90));
    expect(find.byKey(const Key('dashboard-expiry-alert')), findsNothing);
    expect(tester.widget<Badge>(find.byKey(const Key('dashboard-expiring-soon-count'))).isLabelVisible, isFalse);
    final button = tester.widget<ButtonStyleButton>(
        find.byKey(const Key('dashboard-expiring-soon')));
    expect(button.style, isNull, reason: 'its usual colour');
    expect(find.byKey(const Key('dashboard-expiring-soon')), findsOneWidget);
  });

  testWidgets('Chemist features off: neither', (tester) async {
    await pump(tester, alert: null);
    expect(find.byKey(const Key('dashboard-expiry-alert')), findsNothing);
    expect(find.byKey(const Key('dashboard-expiring-soon')), findsNothing);
  });

  testWidgets('a cashier sees Expiring Soon with its count (owner, 2026-12-11), but no stock buttons', (tester) async {
    await pump(tester, alert: const ExpiryAlert(expired: 2, expiringSoon: 1, withinDays: 90), role: UserRole.cashier);
    expect(find.byKey(const Key('dashboard-expiry-alert')), findsNothing);
    expect(find.byKey(const Key('dashboard-expiring-soon')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('dashboard-expiring-soon-count')), matching: find.text('3')),
        findsOneWidget);
    expect(find.text('Inventory'), findsNothing);
    expect(find.text('Categories'), findsNothing);
    expect(find.text('Expenses'), findsNothing);
  });

  testWidgets('a cashier with Chemist features off has no Expiring Soon either', (tester) async {
    await pump(tester, alert: null, role: UserRole.cashier);
    expect(find.byKey(const Key('dashboard-expiring-soon')), findsNothing);
  });

  test('the alert wording', () {
    expect(const ExpiryAlert(expired: 0, expiringSoon: 1, withinDays: 30).message, '1 medicine expires within 30 days.');
    expect(const ExpiryAlert(expired: 3, expiringSoon: 0, withinDays: 30).message, '3 medicines have expired stock.');
    expect(const ExpiryAlert(expired: 2, expiringSoon: 1, withinDays: 60).message,
        '2 medicines have expired stock, and 1 medicine expires within 60 days.');
  });
}

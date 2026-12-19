import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/daos/reports_dao.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/reports_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/reports/reports_screen.dart';

import 'package:intl/intl.dart';

/// The owner, 2026-12-19: "when I select a specific date to view daily sales the moment after choosing the date the sales
/// should show instead of me having to click view sales button" and "in monthly sales I don't want to see the dates JUST
/// WANT ONLY TO SELECT THE months and year to view the report".

User _user(UserRole role) =>
    User(id: 'u-${role.name}', role: role, name: role.name, username: role.name, passwordHash: '', status: 'active');

class _Session extends SessionNotifier {
  _Session(this.first);
  final UserRole first;
  @override
  User? build() => _user(first);
  void become(UserRole role) => state = _user(role);
}

final _now = DateTime.now().toUtc().toIso8601String();

ReportData _data() => ReportData(
      sales: [
        ReportSaleRow(
          id: 'sale-1',
          saleNumber: 'RCPT-0001',
          cashierName: 'Wanjiru',
          saleType: 'retail',
          paymentMethod: 'cash',
          status: 'paid',
          totalCents: 12300,
          createdAt: _now,
          itemNames: 'Soda 500ml',
          cashReceivedCents: 15000,
        ),
        ReportSaleRow(
          id: 'sale-2',
          saleNumber: 'RCPT-0002',
          cashierName: 'Wanjiru',
          saleType: 'retail',
          paymentMethod: 'mpesa_manual',
          status: 'paid',
          totalCents: 45600,
          createdAt: _now,
          itemNames: 'Bread',
          cashReceivedCents: null,
        ),
      ],
      refunds: [
        ReportRefundRow(
          id: 'refund-1',
          saleNumber: 'RFND-0001',
          originalSaleNumber: 'RCPT-0001',
          processedByName: 'Owner',
          paymentMethod: 'cash',
          reason: 'Broken',
          totalCents: 2100,
          createdAt: _now,
          itemNames: 'Soda 500ml',
        ),
      ],
      expenses: [
        ReportExpenseRow(id: 'exp-1', title: 'Transport', note: null, amountCents: 3300, createdAt: _now, enteredByName: 'Owner'),
      ],
      salesTotal: const Money(55800),
      refundsTotal: const Money(2100),
      expensesTotal: const Money(3300),
      grossProfitTotal: const Money(20700),
      netProfit: const Money(17400),
      grandTotal: const Money(52500),
      transactionCount: 2,
      cashReceivedTotal: const Money(12300),
      mpesaTotal: const Money(45600),
    );

String _ordinal(int day) {
  if (day >= 11 && day <= 13) return '${day}th';
  return switch (day % 10) { 1 => '${day}st', 2 => '${day}nd', 3 => '${day}rd', _ => '${day}th' };
}

void main() {
  Future<void> pumpReports(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1366, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(() => _Session(UserRole.admin)),
        reportDataProvider.overrideWith((ref, args) async => _data()),
        reportBusinessSettingsProvider.overrideWith(
          (ref) async => const BusinessSettings(businessName: 'Shop', currency: 'KES', paperWidthMm: 58),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: ReportsScreen())));
    await tester.pumpAndSettle();
  }

  testWidgets('choosing a day shows that day\'s report at once - there is no View Report button', (tester) async {
    await pumpReports(tester);
    expect(find.text('View Report'), findsNothing);
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, 1);
    await tester.tap(find.text('Report date'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('1')).first);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('${_ordinal(1)} ${DateFormat('MMMM').format(first)}'.toUpperCase()), findsOneWidget,
        reason: 'the report is for the chosen day, with nothing else pressed');
    expect(find.text('RCPT-0001'), findsWidgets);
  });

  testWidgets('Monthly Sales: only the year and the twelve months to choose from, and the report shows at once',
      (tester) async {
    await pumpReports(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Monthly Sales'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    expect(find.text(DateFormat('MMMM yyyy').format(now)), findsOneWidget, reason: 'the field shows a month, not a day');

    await tester.tap(find.text('Report month'));
    await tester.pumpAndSettle();
    expect(find.text('Choose the month'), findsOneWidget);
    expect(find.byType(CalendarDatePicker), findsNothing, reason: 'no calendar of days');
    final dialog = find.byType(AlertDialog);
    for (final day in ['15', '28']) {
      expect(find.descendant(of: dialog, matching: find.text(day)), findsNothing, reason: 'no day numbers');
    }
    for (var month = 1; month <= 12; month++) {
      expect(find.descendant(of: dialog, matching: find.text(DateFormat('MMM').format(DateTime(2000, month)))),
          findsOneWidget);
    }
    expect(find.text('${now.year}'), findsOneWidget);
    if (now.month < 12) {
      final later = tester.widget<ButtonStyleButton>(find.byKey(Key('month-picker-${now.month + 1}')));
      expect(later.onPressed, isNull, reason: 'a month still to come cannot be chosen');
    }
    expect(tester.widget<IconButton>(find.byKey(const Key('month-picker-next-year'))).onPressed, isNull);

    await tester.tap(find.byKey(const Key('month-picker-previous-year')));
    await tester.pumpAndSettle();
    expect(find.text('${now.year - 1}'), findsOneWidget);
    await tester.tap(find.byKey(const Key('month-picker-3')));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('MARCH ${now.year - 1}'), findsOneWidget, reason: 'the report is for March, with nothing else pressed');
    expect(find.text('March ${now.year - 1}'), findsOneWidget, reason: 'and the field says so');
  });
}

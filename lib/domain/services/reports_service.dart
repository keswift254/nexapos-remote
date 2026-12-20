import 'package:intl/intl.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/providers.dart';
import '../../core/utils/clock.dart';
import '../../core/utils/money.dart';
import '../../data/local/daos/reports_dao.dart';
import 'shop_sections.dart';

part 'reports_service.g.dart';

@Riverpod(keepAlive: true)
ReportsService reportsService(Ref ref) {
  final db = ref.watch(appDatabaseProvider);
  return ReportsService(db.reportsDao, ref.watch(clockProvider));
}

class DailyStats {
  /// Net of refunds (see SalesStats.totalCents).
  final Money salesTotal;
  final int salesCount;

  /// What was given back in the day (positive).
  final Money refundsTotal;
  final Money expensesTotal;
  final Money grossProfit;
  final Money netProfit;

  const DailyStats({
    required this.salesTotal,
    required this.salesCount,
    this.refundsTotal = const Money.zero(),
    required this.expensesTotal,
    required this.grossProfit,
    required this.netProfit,
  });
}

class DailyPoint {
  final DateTime date;
  final Money salesTotal;
  final Money expensesTotal;
  final Money netProfit;

  const DailyPoint({
    required this.date,
    required this.salesTotal,
    required this.expensesTotal,
    required this.netProfit,
  });
}

/// direction/percent mirror PHP's dashboardPercentChange() exactly,
/// including its "previous is ~zero" special case (current>0 -> +100%,
/// both zero -> flat) - integers make the epsilon PHP needed for float
/// comparison unnecessary, an exact zero check is enough here.
class PercentChange {
  final int percent;
  final String direction;

  const PercentChange({required this.percent, required this.direction});

  factory PercentChange.compare(Money current, Money previous) {
    if (previous.cents == 0) {
      if (current.cents == 0) return const PercentChange(percent: 0, direction: 'flat');
      return const PercentChange(percent: 100, direction: 'up');
    }
    final percent = ((current.cents - previous.cents) / previous.cents.abs() * 100).round();
    final direction = percent > 0 ? 'up' : (percent < 0 ? 'down' : 'flat');
    return PercentChange(percent: percent, direction: direction);
  }
}

/// Date-range aggregation for the dashboard - ported from the PHP
/// reference's salesStatsForDate/grossProfitTotalForDate/
/// expensesTotalForDate (see ReportsDao for the exact SQL each mirrors).
/// Deliberately narrower than PHP's full dashboardChartData: that also
/// builds weekly/monthly/yearly bucketed history views, which is a
/// separate, heavier feature to add later if wanted - this covers
/// "today vs yesterday" plus a simple daily trend.
class ReportsService {
  final ReportsDao _dao;
  final Clock _clock;

  ReportsService(this._dao, this._clock);

  /// "Today" in the shop's own local time, not the injected UTC clock's
  /// raw value - a sale at 1am local time in a UTC+3 shop must count as
  /// today, not still-yesterday-in-UTC.
  DateTime get today {
    final now = _clock.now().toLocal();
    return DateTime(now.year, now.month, now.day);
  }

  Future<DailyStats> statsForLocalDate(DateTime localDate) async {
    final startLocal = DateTime(localDate.year, localDate.month, localDate.day);
    final endLocal = startLocal.add(const Duration(days: 1));
    final startUtc = startLocal.toUtc().toIso8601String();
    final endUtc = endLocal.toUtc().toIso8601String();
    final dateFormat = DateFormat('yyyy-MM-dd');

    final salesStats = await _dao.salesStatsForRange(startUtc, endUtc);
    final grossProfitCents = await _dao.grossProfitCentsForRange(startUtc, endUtc);
    final expensesCents = await _dao.expensesCentsForDateRange(
      dateFormat.format(startLocal),
      dateFormat.format(endLocal),
    );

    final grossProfit = Money(grossProfitCents);
    final expensesTotal = Money(expensesCents);
    return DailyStats(
      salesTotal: Money(salesStats.totalCents),
      salesCount: salesStats.count,
      refundsTotal: Money(salesStats.refundsCents),
      expensesTotal: expensesTotal,
      grossProfit: grossProfit,
      netProfit: grossProfit - expensesTotal,
    );
  }

  Future<List<DailyPoint>> lastNDays(int days) async {
    final points = <DailyPoint>[];
    for (var i = days - 1; i >= 0; i--) {
      final date = today.subtract(Duration(days: i));
      final stats = await statsForLocalDate(date);
      points.add(DailyPoint(
        date: date,
        salesTotal: stats.salesTotal,
        expensesTotal: stats.expensesTotal,
        netProfit: stats.netProfit,
      ));
    }
    return points;
  }

  /// The Prescription register (Chemist features) for local days [startLocal] up to [endLocalExclusive].
  Future<List<PrescriptionRegisterRow>> prescriptionRegister(DateTime startLocal, DateTime endLocalExclusive) =>
      _dao.prescriptionsForRange(startLocal.toUtc().toIso8601String(), endLocalExclusive.toUtc().toIso8601String());

  /// General date-range report backing the Reports screen - unlike
  /// statsForLocalDate/lastNDays (a single day at a time, for the
  /// dashboard), this takes an arbitrary [startLocal, endLocalExclusive)
  /// window so it can serve the daily/monthly/custom-range tabs alike.
  /// grandTotal mirrors PHP's reports.php exactly: salesTotal minus
  /// expensesTotal, NOT cost-adjusted - only the Monthly tab additionally
  /// shows the cost-adjusted netProfit figure; both are computed here so
  /// the screen can pick per tab without a second query.
  Future<ReportData> reportForRange(DateTime startLocal, DateTime endLocalExclusive) async {
    final startUtc = startLocal.toUtc().toIso8601String();
    final endUtc = endLocalExclusive.toUtc().toIso8601String();
    final dateFormat = DateFormat('yyyy-MM-dd');

    final sales = await _dao.salesForRange(startUtc, endUtc);
    final refunds = await _dao.refundsForRange(startUtc, endUtc);
    final expenses = await _dao.expensesForRange(
      dateFormat.format(startLocal),
      dateFormat.format(endLocalExclusive),
    );
    final grossProfitTotal = Money(await _dao.grossProfitCentsForRange(startUtc, endUtc));

    // Paid Sales is what customers paid; Refunds is what went back; Grand Total is what the shop kept.
    final salesTotal = Money(sales.fold<int>(0, (sum, s) => sum + s.totalCents));
    final refundsTotal = Money(refunds.fold<int>(0, (sum, r) => sum + r.totalCents));
    final expensesTotal = Money(expenses.fold<int>(0, (sum, e) => sum + e.amountCents));
    final cashReceivedTotal = Money(sales.fold<int>(0, (sum, s) => sum + s.cashPortionCents));
    final mpesaTotal = Money(sales.fold<int>(0, (sum, s) => sum + s.mpesaPortionCents));

    return ReportData(
      sales: sales,
      refunds: refunds,
      expenses: expenses,
      salesTotal: salesTotal,
      refundsTotal: refundsTotal,
      expensesTotal: expensesTotal,
      grossProfitTotal: grossProfitTotal,
      netProfit: grossProfitTotal - expensesTotal,
      grandTotal: salesTotal - refundsTotal - expensesTotal,
      transactionCount: sales.length,
      cashReceivedTotal: cashReceivedTotal,
      mpesaTotal: mpesaTotal,
    );
  }

  /// Shop sections (2.1.16): the report of one section of the shop - or, with [categoryId], of one of its categories -
  /// for the same period and in the same shape as [reportForRange], so the screen, printing and the PDF need nothing
  /// new.
  ///
  /// A line belongs to the section its product's category is in now (an item typed in at the till, a product with no
  /// category, or a category in no section: General store). A sale counts with only its lines in the section, at their
  /// share of what the customer paid: a discount is spread over the lines in proportion, and so is the cash the cashier
  /// recorded on a sale paid partly in cash. A refund counts the same way. The expenses are those entered for the
  /// section; one category's report has none (an expense is for a section, not a category).
  Future<ReportData> sectionReportForRange(
    DateTime startLocal,
    DateTime endLocalExclusive, {
    required ShopSection section,
    String? categoryId,
  }) async {
    final startUtc = startLocal.toUtc().toIso8601String();
    final endUtc = endLocalExclusive.toUtc().toIso8601String();
    final dateFormat = DateFormat('yyyy-MM-dd');

    bool inScope(ReportSectionLine line) =>
        ShopSection.of(line.categorySection) == section && (categoryId == null || line.categoryId == categoryId);

    final lines = await _dao.sectionLinesForRange(startUtc, endUtc);
    final refundLines = await _dao.sectionRefundLinesOfSalesInRange(startUtc, endUtc);

    // given back so far from each sale of the period, of its lines in scope (positive)
    final refundedBySale = <String, int>{};
    for (final refund in _bySale(refundLines)) {
      final share = _scopedShare(refund, inScope);
      if (share == null) continue;
      final of = refund.first.refundOfSaleId!;
      refundedBySale[of] = (refundedBySale[of] ?? 0) - share.amount;
    }

    final sales = <ReportSaleRow>[];
    final refunds = <ReportRefundRow>[];
    final byCategory = <String, _CategoryTotals>{};
    var profitCents = 0;
    for (final saleLines in _bySale(lines)) {
      final share = _scopedShare(saleLines, inScope);
      if (share == null) continue;
      final first = saleLines.first;
      final isRefund = first.saleType == 'refund';
      profitCents += share.amount - share.cost;
      for (final line in share.lines) {
        final key = line.categoryId ?? '';
        final totals = byCategory[key] ??= _CategoryTotals(line.categoryName ?? 'No category');
        final lineShare = _proportion(line.lineTotalCents, first.saleTotalCents, share.allLinesCents);
        totals.quantity += line.quantity;
        totals.salesCents += lineShare;
        totals.profitCents += lineShare - line.quantity * line.costPriceCents;
      }
      if (isRefund) {
        refunds.add(ReportRefundRow(
          id: first.saleId,
          saleNumber: first.saleNumber,
          originalSaleNumber: first.originalSaleNumber,
          processedByName: first.userName,
          paymentMethod: first.paymentMethod,
          reason: first.refundReason,
          totalCents: -share.amount,
          createdAt: first.createdAt,
          itemNames: share.lines.map((l) => '${l.itemName} x${-l.quantity}').join(', '),
        ));
      } else {
        final types = {for (final l in share.lines) l.priceType};
        sales.add(ReportSaleRow(
          id: first.saleId,
          saleNumber: first.saleNumber,
          cashierName: first.userName,
          saleType: types.contains('retail') && types.contains('wholesale') ? 'retail + wholesale' : first.saleType,
          paymentMethod: first.paymentMethod,
          status: first.status,
          totalCents: share.amount,
          createdAt: first.createdAt,
          itemNames: share.lines.map((l) => '${l.itemName} x${l.quantity}').join(', '),
          cashReceivedCents: first.cashReceivedCents == null
              ? null
              : _proportion(first.cashReceivedCents!, share.amount, first.saleTotalCents),
          refundedCents: refundedBySale[first.saleId] ?? 0,
        ));
      }
    }

    final expenses = categoryId != null
        ? const <ReportExpenseRow>[]
        : [
            for (final e in await _dao.expensesForRange(
              dateFormat.format(startLocal),
              dateFormat.format(endLocalExclusive),
            ))
              if (e.section == section.code) e,
          ];

    final salesTotal = Money(sales.fold<int>(0, (sum, s) => sum + s.totalCents));
    final refundsTotal = Money(refunds.fold<int>(0, (sum, r) => sum + r.totalCents));
    final expensesTotal = Money(expenses.fold<int>(0, (sum, e) => sum + e.amountCents));
    final grossProfitTotal = Money(profitCents);
    return ReportData(
      sales: sales,
      refunds: refunds,
      expenses: expenses,
      salesTotal: salesTotal,
      refundsTotal: refundsTotal,
      expensesTotal: expensesTotal,
      grossProfitTotal: grossProfitTotal,
      netProfit: grossProfitTotal - expensesTotal,
      grandTotal: salesTotal - refundsTotal - expensesTotal,
      transactionCount: sales.length,
      cashReceivedTotal: Money(sales.fold<int>(0, (sum, s) => sum + s.cashPortionCents)),
      mpesaTotal: Money(sales.fold<int>(0, (sum, s) => sum + s.mpesaPortionCents)),
      categoryLines: [
        for (final totals in byCategory.values)
          ReportCategoryLine(
            name: totals.name,
            quantity: totals.quantity,
            sales: Money(totals.salesCents),
            profit: Money(totals.profitCents),
          ),
      ]..sort((a, b) {
          final bySales = b.sales.cents.compareTo(a.sales.cents);
          return bySales != 0 ? bySales : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        }),
      isSectionReport: true,
    );
  }

  /// [lines] cut into one list per sale, keeping their order.
  static List<List<ReportSectionLine>> _bySale(List<ReportSectionLine> lines) {
    final groups = <String, List<ReportSectionLine>>{};
    for (final line in lines) {
      (groups[line.saleId] ??= []).add(line);
    }
    return groups.values.toList();
  }

  /// [part] of [whole] spread over [over] (a share of a sale's total in proportion to its lines), rounded to the cent;
  /// [part] itself when [over] is zero.
  static int _proportion(int part, int whole, int over) => over == 0 ? part : (part * whole / over).round();

  /// One sale's lines in scope: what they come to of the sale's total, what they cost, and all of the sale's lines
  /// added up - or null when none of its lines is in scope.
  static ({int amount, int cost, int allLinesCents, List<ReportSectionLine> lines})? _scopedShare(
    List<ReportSectionLine> saleLines,
    bool Function(ReportSectionLine) inScope,
  ) {
    final scoped = saleLines.where(inScope).toList();
    if (scoped.isEmpty) return null;
    final all = saleLines.fold<int>(0, (sum, l) => sum + l.lineTotalCents);
    final mine = scoped.fold<int>(0, (sum, l) => sum + l.lineTotalCents);
    return (
      amount: _proportion(mine, saleLines.first.saleTotalCents, all),
      cost: scoped.fold<int>(0, (sum, l) => sum + l.quantity * l.costPriceCents),
      allLinesCents: all,
      lines: scoped,
    );
  }
}

class _CategoryTotals {
  _CategoryTotals(this.name);
  final String name;
  int quantity = 0;
  int salesCents = 0;
  int profitCents = 0;
}

/// Shop sections: one category's line in a section report ("By category").
class ReportCategoryLine {
  final String name;

  /// Items sold, less any given back.
  final int quantity;

  /// What the category's lines came to (net of refunds), and that less what they cost.
  final Money sales;
  final Money profit;

  const ReportCategoryLine({required this.name, required this.quantity, required this.sales, required this.profit});
}

class ReportData {
  final List<ReportSaleRow> sales;
  final List<ReportRefundRow> refunds;
  final List<ReportExpenseRow> expenses;
  final Money salesTotal;
  final Money refundsTotal;
  final Money expensesTotal;
  final Money grossProfitTotal;
  final Money netProfit;
  final Money grandTotal;
  final int transactionCount;
  final Money cashReceivedTotal;
  final Money mpesaTotal;

  /// Shop sections (2.1.16): a section report's sales by category (empty for the whole shop).
  final List<ReportCategoryLine> categoryLines;

  /// Shop sections: this is one section's report (or one of its categories').
  final bool isSectionReport;

  const ReportData({
    required this.sales,
    this.refunds = const [],
    required this.expenses,
    required this.salesTotal,
    this.refundsTotal = const Money.zero(),
    required this.expensesTotal,
    required this.grossProfitTotal,
    required this.netProfit,
    required this.grandTotal,
    required this.transactionCount,
    required this.cashReceivedTotal,
    required this.mpesaTotal,
    this.categoryLines = const [],
    this.isSectionReport = false,
  });
}

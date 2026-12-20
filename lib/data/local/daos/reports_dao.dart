import 'package:drift/drift.dart';
import '../database.dart';
import '../tables/sales_table.dart';
import '../tables/sale_items_table.dart';
import '../tables/expenses_table.dart';
import '../tables/users_table.dart';

part 'reports_dao.g.dart';

class SalesStats {
  /// Net of refunds: a refund is a sale with negative amounts, so it simply comes off the total.
  final int totalCents;

  /// Real sales only - a refund is not a transaction.
  final int count;

  /// What was given back in the period (a positive amount).
  final int refundsCents;

  const SalesStats({required this.totalCents, required this.count, this.refundsCents = 0});
}

/// One line of the Prescription register (Chemist features): a sale made on a prescription.
class PrescriptionRegisterRow {
  final String saleId;
  final String saleNumber;

  /// UTC ISO-8601, as stored.
  final String createdAt;
  final String patientName;
  final String prescriberName;
  final String prescriptionNumber;
  final String cashierName;

  /// "Amoxil x1, Panadol Strip (10) x2" - every line of the sale.
  final String itemNames;
  final int totalCents;

  /// How much of the sale has been given back since (positive; 0 when nothing has).
  final int refundedCents;

  const PrescriptionRegisterRow({
    required this.saleId,
    required this.saleNumber,
    required this.createdAt,
    required this.patientName,
    required this.prescriberName,
    required this.prescriptionNumber,
    required this.cashierName,
    required this.itemNames,
    required this.totalCents,
    required this.refundedCents,
  });

  /// '' for a sale nothing was given back from, else 'Refunded' or 'Part refunded'.
  String get refundNote {
    if (refundedCents <= 0) return '';
    return refundedCents >= totalCents ? 'Refunded' : 'Part refunded';
  }
}

class ReportSaleRow {
  final String id;
  final String saleNumber;
  final String cashierName;
  final String saleType;
  final String paymentMethod;
  final String status;
  final int totalCents;
  final String createdAt;

  /// Comma-joined "name xQty" per line item, or null if (unexpectedly)
  /// the sale has none - mirrors PHP's GROUP_CONCAT, which the view
  /// falls back to the sale number for.
  final String? itemNames;

  /// Only ever set for paymentMethod=='cash' (the cashier's own tendered
  /// amount) or a split paymentMethod=='paystack' sale (the cash portion
  /// collected before the M-Pesa gateway charge covered the rest) - see
  /// Sale.isSplitPayment/gatewayPortion, which this mirrors for the
  /// report's cash-vs-M-Pesa split totals.
  final int? cashReceivedCents;

  /// How much of this sale has been given back so far (positive; 0 when nothing has).
  final int refundedCents;

  const ReportSaleRow({
    required this.id,
    required this.saleNumber,
    required this.cashierName,
    required this.saleType,
    required this.paymentMethod,
    required this.status,
    required this.totalCents,
    required this.createdAt,
    required this.itemNames,
    required this.cashReceivedCents,
    this.refundedCents = 0,
  });

  /// 'refunded' once all of it has gone back, 'part refunded' while only some has, else the status as stored.
  String get statusLabel {
    if (refundedCents <= 0) return status;
    return refundedCents >= totalCents ? 'refunded' : 'part refunded';
  }

  static const _mpesaFamily = {'paystack', 'mpesa', 'mpesa_manual', 'intasend'};

  /// The portion of this sale actually paid in cash - the whole total
  /// for a plain cash sale, or just the recorded cash-received amount
  /// for a split cash+M-Pesa sale, or zero for anything else.
  int get cashPortionCents {
    if (paymentMethod == 'cash') return totalCents;
    if (_mpesaFamily.contains(paymentMethod)) return cashReceivedCents ?? 0;
    return 0;
  }

  /// The portion of this sale settled via an M-Pesa-family gateway -
  /// the whole total for a plain paystack/mpesa/intasend sale, or just
  /// the gateway portion (total minus cash already collected) for a
  /// split sale.
  int get mpesaPortionCents {
    if (!_mpesaFamily.contains(paymentMethod)) return 0;
    return totalCents - (cashReceivedCents ?? 0);
  }
}

/// One refund in the Reports screen's Refunds table (all amounts positive: money that went back).
class ReportRefundRow {
  final String id;
  final String saleNumber;

  /// The sale this refund gives back (null only if that sale has not reached this device yet).
  final String? originalSaleNumber;
  final String processedByName;
  final String paymentMethod;
  final String? reason;
  final int totalCents;
  final String createdAt;
  final String? itemNames;

  const ReportRefundRow({
    required this.id,
    required this.saleNumber,
    required this.originalSaleNumber,
    required this.processedByName,
    required this.paymentMethod,
    required this.reason,
    required this.totalCents,
    required this.createdAt,
    required this.itemNames,
  });
}

class ReportExpenseRow {
  final String id;
  final String title;
  final String? note;
  final int amountCents;
  final String createdAt;
  final String enteredByName;

  /// Shop sections (2.1.16): what the expense is for - a section's code, 'shop', or null (the whole shop).
  final String? section;

  const ReportExpenseRow({
    required this.id,
    required this.title,
    required this.note,
    required this.amountCents,
    required this.createdAt,
    required this.enteredByName,
    this.section,
  });
}

/// Shop sections (2.1.16): one line of a paid sale or refund, with what the section report needs of its sale and of its
/// product's category (as the category is now).
class ReportSectionLine {
  final String saleId;
  final String saleNumber;

  /// 'retail', 'wholesale' or 'refund'.
  final String saleType;
  final String paymentMethod;
  final String status;
  final String createdAt;
  final String userName;

  /// The sale's own total (after its discount) and the cash the cashier recorded for it, as for the whole-shop report.
  final int saleTotalCents;
  final int? cashReceivedCents;

  /// A refund: the sale it gives back, its number, and the reason.
  final String? refundOfSaleId;
  final String? originalSaleNumber;
  final String? refundReason;

  /// "Panadol Strip (10)" - the item name with its pack.
  final String itemName;
  final int quantity;
  final int lineTotalCents;
  final int costPriceCents;
  final String? priceType;

  /// The product's category now (null for an item typed in at the till, or a product with no category).
  final String? categoryId;
  final String? categoryName;
  final String? categorySection;

  const ReportSectionLine({
    required this.saleId,
    required this.saleNumber,
    required this.saleType,
    required this.paymentMethod,
    required this.status,
    required this.createdAt,
    required this.userName,
    required this.saleTotalCents,
    required this.cashReceivedCents,
    required this.refundOfSaleId,
    required this.originalSaleNumber,
    required this.refundReason,
    required this.itemName,
    required this.quantity,
    required this.lineTotalCents,
    required this.costPriceCents,
    required this.priceType,
    required this.categoryId,
    required this.categoryName,
    required this.categorySection,
  });
}

/// Reporting queries - both plain aggregates (used by the dashboard)
/// and the row-level listings behind the Reports screen. Kept as raw
/// SQL rather than Drift's query builder throughout, since both shapes
/// (a per-sale cost subquery, and a GROUP_CONCAT of line items) are
/// exactly what the builder makes awkward - ported directly from the
/// PHP dashboard/reports pages' own SQL, confirmed against their real
/// queries rather than re-derived from scratch.
@DriftAccessor(tables: [Sales, SaleItems, Expenses, Users])
class ReportsDao extends DatabaseAccessor<AppDatabase> with _$ReportsDaoMixin {
  ReportsDao(super.db);

  /// " Strip (10)" after the item name of a line sold by the pack (Chemist features), nothing on a line of single
  /// units - "Panadol Strip (10) x2", the way the till and the receipt name it. Needs the sale_items alias si.
  static const _packLabelSql =
      "CASE WHEN si.pack_name IS NOT NULL THEN ' ' || si.pack_name || ' (' || COALESCE(si.pack_units, 1) || ')' ELSE '' END";

  /// The Prescription register (Chemist features): every sale made on a prescription in the period, oldest first
  /// (a register reads in the order medicines were dispensed). Only sales that went through - not one still waiting
  /// for its M-Pesa payment or cancelled - and never a refund (it carries no prescription of its own).
  Future<List<PrescriptionRegisterRow>> prescriptionsForRange(String startIsoUtc, String endIsoUtc) async {
    final rows = await customSelect(
      '''
      SELECT
        s.id AS id,
        s.sale_number AS sale_number,
        s.created_at AS created_at,
        s.patient_name AS patient_name,
        s.prescriber_name AS prescriber_name,
        s.prescription_number AS prescription_number,
        COALESCE(u.name, '') AS cashier_name,
        s.total_cents AS total_cents,
        COALESCE((SELECT SUM(-r.total_cents) FROM sales r
                  WHERE r.refund_of_sale_id = s.id AND r.sale_type = 'refund' AND r.status = 'paid'
                    AND r.deleted_at IS NULL), 0) AS refunded_cents,
        (SELECT GROUP_CONCAT(si.item_name || $_packLabelSql || ' x' || si.quantity, ', ')
           FROM sale_items si WHERE si.sale_id = s.id AND si.deleted_at IS NULL) AS item_names
      FROM sales s
      LEFT JOIN users u ON u.id = s.user_id
      WHERE s.prescription_number IS NOT NULL AND TRIM(s.prescription_number) <> ''
        AND s.status = 'paid' AND s.sale_type <> 'refund'
        AND s.created_at >= ?1 AND s.created_at < ?2 AND s.deleted_at IS NULL
      ORDER BY s.created_at ASC, s.sale_number ASC
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems, users},
    ).get();
    return rows
        .map((row) => PrescriptionRegisterRow(
              saleId: row.read<String>('id'),
              saleNumber: row.read<String>('sale_number'),
              createdAt: row.read<String>('created_at'),
              patientName: row.readNullable<String>('patient_name') ?? '',
              prescriberName: row.readNullable<String>('prescriber_name') ?? '',
              prescriptionNumber: row.read<String>('prescription_number'),
              cashierName: row.read<String>('cashier_name'),
              itemNames: row.readNullable<String>('item_names') ?? '',
              totalCents: row.read<int>('total_cents'),
              refundedCents: row.read<int>('refunded_cents'),
            ))
        .toList();
  }

  Future<SalesStats> salesStatsForRange(String startIsoUtc, String endIsoUtc) async {
    final row = await customSelect(
      '''
      SELECT COALESCE(SUM(total_cents), 0) AS total_cents,
             COUNT(CASE WHEN sale_type <> 'refund' THEN 1 END) AS count,
             COALESCE(SUM(CASE WHEN sale_type = 'refund' THEN -total_cents ELSE 0 END), 0) AS refunds_cents
      FROM sales
      WHERE status = 'paid' AND created_at >= ?1 AND created_at < ?2 AND deleted_at IS NULL
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales},
    ).getSingle();
    return SalesStats(
      totalCents: row.read<int>('total_cents'),
      count: row.read<int>('count'),
      refundsCents: row.read<int>('refunds_cents'),
    );
  }

  /// Mirrors PHP's grossProfitTotalForDate: per-sale cost is summed
  /// first, then subtracted from that sale's (already discount-applied)
  /// total, THEN summed across sales - not a flat
  /// sum(unit_price - cost_price) across every item, which would double
  /// count discounts against the margin.
  Future<int> grossProfitCentsForRange(String startIsoUtc, String endIsoUtc) async {
    final row = await customSelect(
      '''
      SELECT COALESCE(SUM(s.total_cents - COALESCE(sc.cost_total_cents, 0)), 0) AS gross_profit_cents
      FROM sales s
      LEFT JOIN (
        SELECT sale_id, SUM(quantity * cost_price_cents) AS cost_total_cents
        FROM sale_items
        WHERE deleted_at IS NULL
        GROUP BY sale_id
      ) sc ON sc.sale_id = s.id
      WHERE s.status = 'paid' AND s.created_at >= ?1 AND s.created_at < ?2 AND s.deleted_at IS NULL
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems},
    ).getSingle();
    return row.read<int>('gross_profit_cents');
  }

  /// expense_date is a plain calendar date (no time-of-day), unlike
  /// created_at - so this takes local yyyy-MM-dd boundaries directly,
  /// not UTC instants.
  Future<int> expensesCentsForDateRange(String startDateLocal, String endDateLocal) async {
    final row = await customSelect(
      '''
      SELECT COALESCE(SUM(amount_cents), 0) AS total_cents
      FROM expenses
      WHERE expense_date >= ?1 AND expense_date < ?2 AND deleted_at IS NULL
      ''',
      variables: [Variable.withString(startDateLocal), Variable.withString(endDateLocal)],
      readsFrom: {expenses},
    ).getSingle();
    return row.read<int>('total_cents');
  }

  /// Powers the Reports screen's Sales table - newest first, matching
  /// PHP's `ORDER BY sales.created_at DESC`.
  Future<List<ReportSaleRow>> salesForRange(String startIsoUtc, String endIsoUtc) async {
    final rows = await customSelect(
      '''
      SELECT
        s.id AS id,
        s.sale_number AS sale_number,
        u.name AS cashier_name,
        -- a sale whose lines mix retail and wholesale prices (1.0.101) says so
        CASE WHEN SUM(si.price_type = 'wholesale') > 0 AND SUM(si.price_type = 'retail') > 0
             THEN 'retail + wholesale' ELSE s.sale_type END AS sale_type,
        s.payment_method AS payment_method,
        s.status AS status,
        s.total_cents AS total_cents,
        s.created_at AS created_at,
        s.cash_received_cents AS cash_received_cents,
        COALESCE((SELECT SUM(-r.total_cents) FROM sales r
                  WHERE r.refund_of_sale_id = s.id AND r.sale_type = 'refund' AND r.status = 'paid'
                    AND r.deleted_at IS NULL), 0) AS refunded_cents,
        GROUP_CONCAT(si.item_name || $_packLabelSql || ' x' || si.quantity, ', ') AS item_names
      FROM sales s
      JOIN users u ON u.id = s.user_id
      LEFT JOIN sale_items si ON si.sale_id = s.id AND si.deleted_at IS NULL
      WHERE s.status = 'paid' AND s.sale_type <> 'refund' AND s.created_at >= ?1 AND s.created_at < ?2 AND s.deleted_at IS NULL
      GROUP BY s.id
      ORDER BY s.created_at DESC
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems, users},
    ).get();
    return rows
        .map((row) => ReportSaleRow(
              id: row.read<String>('id'),
              saleNumber: row.read<String>('sale_number'),
              cashierName: row.read<String>('cashier_name'),
              saleType: row.read<String>('sale_type'),
              paymentMethod: row.read<String>('payment_method'),
              status: row.read<String>('status'),
              totalCents: row.read<int>('total_cents'),
              createdAt: row.read<String>('created_at'),
              itemNames: row.readNullable<String>('item_names'),
              cashReceivedCents: row.readNullable<int>('cash_received_cents'),
              refundedCents: row.read<int>('refunded_cents'),
            ))
        .toList();
  }

  /// Powers the Reports screen's Refunds table - newest first, like the Sales table.
  Future<List<ReportRefundRow>> refundsForRange(String startIsoUtc, String endIsoUtc) async {
    final rows = await customSelect(
      '''
      SELECT
        r.id AS id,
        r.sale_number AS sale_number,
        o.sale_number AS original_sale_number,
        u.name AS processed_by,
        r.payment_method AS payment_method,
        r.refund_reason AS refund_reason,
        -r.total_cents AS total_cents,
        r.created_at AS created_at,
        GROUP_CONCAT(si.item_name || $_packLabelSql || ' x' || (-si.quantity), ', ') AS item_names
      FROM sales r
      JOIN users u ON u.id = r.user_id
      LEFT JOIN sales o ON o.id = r.refund_of_sale_id
      LEFT JOIN sale_items si ON si.sale_id = r.id AND si.deleted_at IS NULL
      WHERE r.sale_type = 'refund' AND r.status = 'paid' AND r.created_at >= ?1 AND r.created_at < ?2 AND r.deleted_at IS NULL
      GROUP BY r.id
      ORDER BY r.created_at DESC
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems, users},
    ).get();
    return rows
        .map((row) => ReportRefundRow(
              id: row.read<String>('id'),
              saleNumber: row.read<String>('sale_number'),
              originalSaleNumber: row.readNullable<String>('original_sale_number'),
              processedByName: row.read<String>('processed_by'),
              paymentMethod: row.read<String>('payment_method'),
              reason: row.readNullable<String>('refund_reason'),
              totalCents: row.read<int>('total_cents'),
              createdAt: row.read<String>('created_at'),
              itemNames: row.readNullable<String>('item_names'),
            ))
        .toList();
  }

  /// Powers the Reports screen's Expenses table - oldest first, matching
  /// PHP's `ORDER BY expense_date ASC, created_at ASC, id ASC` (the
  /// opposite order from the single-day Expenses management screen,
  /// which shows newest first - two different views of the same table).
  Future<List<ReportExpenseRow>> expensesForRange(String startDateLocal, String endDateLocal) async {
    final rows = await customSelect(
      '''
      SELECT
        e.id AS id,
        e.title AS title,
        e.note AS note,
        e.amount_cents AS amount_cents,
        e.created_at AS created_at,
        COALESCE(u.name, 'System Admin') AS entered_by_name,
        e.section AS section
      FROM expenses e
      LEFT JOIN users u ON u.id = e.user_id
      WHERE e.expense_date >= ?1 AND e.expense_date < ?2 AND e.deleted_at IS NULL
      ORDER BY e.expense_date ASC, e.created_at ASC, e.id ASC
      ''',
      variables: [Variable.withString(startDateLocal), Variable.withString(endDateLocal)],
      readsFrom: {expenses, users},
    ).get();
    return rows
        .map((row) => ReportExpenseRow(
              id: row.read<String>('id'),
              title: row.read<String>('title'),
              note: row.readNullable<String>('note'),
              amountCents: row.read<int>('amount_cents'),
              createdAt: row.read<String>('created_at'),
              enteredByName: row.read<String>('entered_by_name'),
              section: row.readNullable<String>('section'),
            ))
        .toList();
  }

  static const _sectionLineSelect = '''
      SELECT
        s.id AS sale_id, s.sale_number AS sale_number, s.sale_type AS sale_type, s.payment_method AS payment_method,
        s.status AS status, s.created_at AS created_at, u.name AS user_name, s.total_cents AS sale_total_cents,
        s.cash_received_cents AS cash_received_cents, s.refund_of_sale_id AS refund_of_sale_id,
        o.sale_number AS original_sale_number, s.refund_reason AS refund_reason,
        si.item_name || $_packLabelSql AS item_name, si.quantity AS quantity, si.line_total_cents AS line_total_cents,
        si.cost_price_cents AS cost_price_cents, si.price_type AS price_type,
        c.id AS category_id, c.name AS category_name, c.section AS category_section
      FROM sales s
      JOIN users u ON u.id = s.user_id
      JOIN sale_items si ON si.sale_id = s.id AND si.deleted_at IS NULL
      LEFT JOIN products p ON p.id = si.product_id
      LEFT JOIN categories c ON c.id = p.category_id
      LEFT JOIN sales o ON o.id = s.refund_of_sale_id''';

  ReportSectionLine _sectionLine(QueryRow row) => ReportSectionLine(
        saleId: row.read<String>('sale_id'),
        saleNumber: row.read<String>('sale_number'),
        saleType: row.read<String>('sale_type'),
        paymentMethod: row.read<String>('payment_method'),
        status: row.read<String>('status'),
        createdAt: row.read<String>('created_at'),
        userName: row.read<String>('user_name'),
        saleTotalCents: row.read<int>('sale_total_cents'),
        cashReceivedCents: row.readNullable<int>('cash_received_cents'),
        refundOfSaleId: row.readNullable<String>('refund_of_sale_id'),
        originalSaleNumber: row.readNullable<String>('original_sale_number'),
        refundReason: row.readNullable<String>('refund_reason'),
        itemName: row.read<String>('item_name'),
        quantity: row.read<int>('quantity'),
        lineTotalCents: row.read<int>('line_total_cents'),
        costPriceCents: row.read<int>('cost_price_cents'),
        priceType: row.readNullable<String>('price_type'),
        categoryId: row.readNullable<String>('category_id'),
        categoryName: row.readNullable<String>('category_name'),
        categorySection: row.readNullable<String>('category_section'),
      );

  /// Shop sections (2.1.16): every line of every paid sale and refund in the period (the same sales the whole-shop
  /// report counts), newest sale first, the lines of a sale in the order they were rung up.
  Future<List<ReportSectionLine>> sectionLinesForRange(String startIsoUtc, String endIsoUtc) async {
    final rows = await customSelect(
      '''
      $_sectionLineSelect
      WHERE s.status = 'paid' AND s.created_at >= ?1 AND s.created_at < ?2 AND s.deleted_at IS NULL
      ORDER BY s.created_at DESC, s.id, si.rowid
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems, users, attachedDatabase.products, attachedDatabase.categories},
    ).get();
    return rows.map(_sectionLine).toList();
  }

  /// Shop sections: the lines of every refund (whenever it was made) of a paid sale made in the period - for each sale's
  /// "refunded" / "part refunded" status in a section report.
  Future<List<ReportSectionLine>> sectionRefundLinesOfSalesInRange(String startIsoUtc, String endIsoUtc) async {
    final rows = await customSelect(
      '''
      $_sectionLineSelect
      WHERE s.sale_type = 'refund' AND s.status = 'paid' AND s.deleted_at IS NULL
        AND s.refund_of_sale_id IN (SELECT id FROM sales WHERE status = 'paid' AND sale_type <> 'refund'
          AND created_at >= ?1 AND created_at < ?2 AND deleted_at IS NULL)
      ''',
      variables: [Variable.withString(startIsoUtc), Variable.withString(endIsoUtc)],
      readsFrom: {sales, saleItems, users, attachedDatabase.products, attachedDatabase.categories},
    ).get();
    return rows.map(_sectionLine).toList();
  }
}

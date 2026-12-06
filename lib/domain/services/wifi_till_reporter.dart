import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../data/payments/payment_inbox_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../entities/paystack_credentials.dart';
import 'paystack_credentials_service.dart';
import 'wifi_till_inbox.dart';
import 'wifi_till_listener.dart';

final wifiTillReporterProvider = Provider<WifiTillReporter>(
  (ref) => WifiTillReporter(
    listener: ref.read(wifiTillListenerProvider),
    gateway: ref.read(paymentInboxGatewayProvider),
    loadCredentials: () => ref.read(paystackCredentialsServiceProvider).load(),
  ),
);

/// On the device that receives the till phone's messages over the Wi-Fi: tells the shop server about every code used in
/// the Wi-Fi inbox while the server could not be asked (no internet, or its message had not reached the server), and frees
/// there what was freed here. Until it has, a till checking on the server alone could use the same code again; once the
/// server says another sale already used a code, the inbox marks it a conflict for the owner (Settings > M-Pesa Till Phone).
///
/// It also looks for every message that came over the Wi-Fi on the shop server, which gets the till phone's messages too:
/// a message the server never gets, or has for another amount, may be made up, and the inbox flags it for the owner (see
/// WifiTillInbox.compareWithServer). A new message is looked for within seconds, the others every [laterEvery].
///
/// Run often (see app.dart); does nothing where the Wi-Fi inbox was never used, and nothing without internet.
class WifiTillReporter {
  WifiTillReporter({
    required this.listener,
    required this.gateway,
    required this.loadCredentials,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final WifiTillListener listener;
  final PaymentInboxGateway gateway;
  final Future<PaystackCredentials> Function() loadCredentials;
  final DateTime Function() _now;

  /// How often messages that are not new are looked for on the shop server again.
  static const laterEvery = Duration(minutes: 5);

  bool _running = false;
  DateTime? _lastLook;

  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await _run();
    } catch (_) {
      // Tried again on the next run.
    } finally {
      _running = false;
    }
  }

  Future<void> _run() async {
    if (!await listener.inboxInUse()) return;
    final inbox = listener.inbox;
    final releases = await inbox.pendingReleases();
    final reports = await inbox.pendingReports();
    final look = await inbox.serverCheckNeeded();
    final now = _now();
    final last = _lastLook;
    final lookNow = look != null && (look.soon || last == null || now.difference(last) >= laterEvery);
    if (releases.isEmpty && reports.isEmpty && !lookNow) return;
    final credentials = await loadCredentials();
    if (!credentials.isConfigured) return;

    // Frees first: a code freed here and then used on another sale must be free on the server before that is reported.
    for (final release in releases) {
      try {
        await gateway.releaseChecked(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          code: release.code,
          saleId: release.saleId,
        );
        await inbox.releaseReported(code: release.code, saleId: release.saleId);
      } on PaystackOfflineException {
        return;
      } catch (_) {
        // This one again next time.
      }
    }
    for (final report in reports) {
      try {
        final payment = await gateway.reportClaim(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          code: report.code,
          saleId: report.saleId,
          saleNumber: report.saleNumber,
          amount: Money(report.amountCents),
        );
        await inbox.reported(code: report.code, saleId: report.saleId);
        // The server's answer says whether the till phone's message reached it too.
        await inbox.compareWithServer([_witness(payment)], partial: true);
      } on TillClaimRefused catch (refused) {
        if (refused.reason == 'used') {
          await inbox.reported(code: report.code, saleId: report.saleId, usedOnSale: refused.usedOnSale ?? '?');
        }
        // Anything else (an older server): this one again next time.
      } on PaystackOfflineException {
        return;
      } catch (_) {
        // This one again next time.
      }
    }
    if (lookNow) {
      _lastLook = now;
      final listed = await gateway.list(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey, hours: look.hours);
      await inbox.compareWithServer(
        [for (final payment in listed.payments) _witness(payment)],
        full: listed.payments.length >= PaymentInboxGateway.listLimit,
      );
    }
  }

  static WifiTillServerPayment _witness(TillPayment payment) => (
        code: payment.code,
        messageReceived: payment.messageReceived,
        amountCents: payment.amount?.cents,
        at: payment.receivedAt ?? payment.usedAt,
      );
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../data/payments/payment_inbox_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../entities/paystack_credentials.dart';
import 'paystack_credentials_service.dart';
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
/// Run often (see app.dart); does nothing where the Wi-Fi inbox was never used, and nothing without internet.
class WifiTillReporter {
  WifiTillReporter({required this.listener, required this.gateway, required this.loadCredentials});

  final WifiTillListener listener;
  final PaymentInboxGateway gateway;
  final Future<PaystackCredentials> Function() loadCredentials;

  bool _running = false;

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
    if (releases.isEmpty && reports.isEmpty) return;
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
        await gateway.reportClaim(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          code: report.code,
          saleId: report.saleId,
          saleNumber: report.saleNumber,
          amount: Money(report.amountCents),
        );
        await inbox.reported(code: report.code, saleId: report.saleId);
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
  }
}

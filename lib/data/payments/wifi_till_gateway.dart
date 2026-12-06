import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../domain/services/lan_sync_service.dart';
import '../../domain/services/wifi_till_inbox.dart';
import '../../domain/services/wifi_till_listener.dart';
import 'payment_inbox_gateway.dart';
import 'platform_http_client.dart';

/// The shop's payment inbox "over the Wi-Fi" as a till sees it: the inbox of the device that receives the till phone's
/// messages on the shop's network - this device's own when it is that device, else asked over the LAN (encrypted with the
/// shop's LAN key, see LanSyncService.askTillInbox). Works with no internet. Its answers have the shop server's shape and
/// reasons, so they read as [TillPayment] and [TillClaimRefused] like the server's.
final wifiTillGatewayProvider = Provider<WifiTillGateway>(
  (ref) => WifiTillGateway(
    ownInbox: () {
      final listener = ref.read(wifiTillListenerProvider);
      return listener.listening ? listener.inbox : null;
    },
    ask: (request) => ref.read(lanSyncServiceProvider).askTillInbox(request),
    peerKnown: () => ref.read(lanSyncServiceProvider).tillPeer != null,
  ),
);

/// No device of the shop that receives over the Wi-Fi answered (none is on, it is switched off, or it went quiet).
class WifiTillUnreachable implements Exception {
  const WifiTillUnreachable();

  @override
  String toString() => 'No device of the shop receives M-Pesa payments over the Wi-Fi right now.';
}

class WifiTillGateway {
  WifiTillGateway({required this.ownInbox, required this.ask, required this.peerKnown});

  /// Nothing over the Wi-Fi (the web, and tests that do not use it).
  WifiTillGateway.none()
      : ownInbox = _noInbox,
        ask = _noAnswer,
        peerKnown = _never;

  /// This device's own inbox while it receives over the Wi-Fi; null otherwise.
  final WifiTillInbox? Function() ownInbox;

  /// Asks another device of the shop; null when none answered.
  final Future<Map<String, dynamic>?> Function(Map<String, dynamic> request) ask;

  /// Whether another device of the shop said lately that it receives over the Wi-Fi.
  final bool Function() peerKnown;

  /// Whether there is a Wi-Fi inbox to ask at all.
  bool get available => ownInbox() != null || peerKnown();

  Future<Map<String, dynamic>> _send(Map<String, dynamic> request) async {
    final Map<String, dynamic>? answer;
    try {
      final inbox = ownInbox();
      answer = inbox != null ? await inbox.handle(request) : await ask(request);
    } catch (_) {
      // The inbox's file could not be written, say: as good as no answer.
      throw const WifiTillUnreachable();
    }
    if (answer == null || (answer['ok'] != true && answer['reason'] == 'not_listening')) {
      throw const WifiTillUnreachable();
    }
    return answer;
  }

  /// What arrived (and what was used) in the last [hours] hours, newest first.
  Future<List<TillPayment>> list({int hours = 24}) async {
    final answer = await _send({'op': 'list', 'hours': hours.clamp(1, 72)});
    final rows = answer['payments'];
    if (answer['ok'] != true || rows is! List) throw const WifiTillUnreachable();
    return [
      for (final row in rows)
        if (row is Map) TillPayment.fromJson(row.cast<String, dynamic>()),
    ].where((payment) => payment.code.isNotEmpty).toList();
  }

  /// Uses [code] on the sale - the shop server's rules (see WifiTillInbox.claim). Throws [TillClaimRefused] when the inbox
  /// says no, [WifiTillUnreachable] when no inbox answered (the code may then be held for this sale or not: [release] it).
  /// [serverNotReceived]: the shop server was asked first and has no message for the code - a device that receives over the
  /// Wi-Fi since 2.1.4 then refuses one only it has (`not_on_server`) while the server gets the till phone's messages.
  Future<TillPayment> claim({
    required String code,
    required String saleId,
    required String saleNumber,
    required Money amount,
    bool requireMessage = true,
    bool acceptAmount = false,
    bool alreadyOnline = false,
    bool serverNotReceived = false,
  }) async {
    final answer = await _send({
      'op': 'claim',
      'code': code,
      'sale_id': saleId,
      'sale_number': saleNumber,
      'amount_cents': amount.cents,
      'require_message': requireMessage,
      'accept_amount': acceptAmount,
      'already_online': alreadyOnline,
      if (serverNotReceived) 'server_not_received': true,
    });
    if (answer['ok'] != true) throw _refused(answer);
    final payment = answer['payment'];
    if (payment is! Map) throw const WifiTillUnreachable();
    final read = TillPayment.fromJson(payment.cast<String, dynamic>());
    if (read.code != code) throw const WifiTillUnreachable();
    return read;
  }

  /// Gives a code back (its sale was not saved after all). Best effort, like the shop server's.
  Future<void> release({required String code, required String saleId}) async {
    try {
      await _send({'op': 'release', 'code': code, 'sale_id': saleId});
    } catch (_) {}
  }

  /// Archives a payment that arrived (no longer suggested at checkout) or suggests it again.
  Future<TillPayment> archive({required String code, bool archived = true}) async {
    final Map<String, dynamic> answer;
    try {
      answer = await _send({'op': 'archive', 'code': code, 'archived': archived});
    } on WifiTillUnreachable {
      throw const PaystackOfflineException();
    }
    final payment = answer['payment'];
    if (answer['ok'] != true || payment is! Map) {
      final message = answer['message'];
      throw PaystackException(message is String && message.isNotEmpty ? message : 'The shop has no M-Pesa payment with this code.');
    }
    return TillPayment.fromJson(payment.cast<String, dynamic>());
  }

  TillClaimRefused _refused(Map<String, dynamic> answer) {
    final reason = answer['reason'];
    final message = answer['message'];
    final paid = answer['amount_cents'];
    final usedOn = answer['sale_number'];
    return TillClaimRefused(
      reason is String && reason.isNotEmpty ? reason : 'unavailable',
      message is String && message.isNotEmpty ? message : 'The M-Pesa payment could not be checked over the Wi-Fi.',
      paidAmount: paid is int ? Money(paid) : null,
      usedOnSale: usedOn is String && usedOn.isNotEmpty ? usedOn : null,
    );
  }
}

WifiTillInbox? _noInbox() => null;

Future<Map<String, dynamic>?> _noAnswer(Map<String, dynamic> request) async => null;

bool _never() => false;

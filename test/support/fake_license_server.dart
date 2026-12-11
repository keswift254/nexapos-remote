import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A scripted stand-in for the license server's buy-a-license actions (plans,
/// checkout_start, checkout_status), restoring a license (restore_start,
/// restore_confirm) plus activate, for tests. What each call
/// answers is set by the test; every call is counted and recorded.
class FakeLicenseServer {
  bool offline = false;
  bool purchasingEnabled = true;
  List<Map<String, dynamic>> plans = [
    {'id': 'm3', 'label': '3 months', 'months': 3, 'amount_kes': 1500},
    {'id': 'm6', 'label': '6 months', 'months': 6, 'amount_kes': 3000},
    {'id': 'm12', 'label': '1 year', 'months': 12, 'amount_kes': 4800},
  ];

  /// Overrides the answer to checkout_start (e.g. a 429 or 503).
  http.Response? startAnswer;
  String reference = 'nxl-test0001';
  String paymentUrl = 'https://checkout.paystack.com/test0001';

  /// What checkout_status answers, one per call in order; the LAST one repeats.
  /// A Map is a 200 JSON answer; an http.Response is sent as is; an Exception is thrown.
  List<Object> statusScript = [
    {'success': true, 'status': 'pending'},
  ];

  /// Overrides the answer to activate (default: success).
  http.Response? activateAnswer;

  /// Overrides the answer to restore_start (e.g. a 429 or 502).
  http.Response? restoreStartAnswer;

  /// The one code restore_confirm accepts; anything else is "not right".
  String restoreCode = '123456';

  /// Overrides the answer to restore_confirm (beats [restoreCode]).
  http.Response? restoreConfirmAnswer;

  /// The key restore_confirm hands back when the code is right.
  static const restoredLicenseCode = 'REST234567';

  /// "Confirm your email" before paying (2.1.8). False plays a server from before it (404 "Unknown action.").
  bool emailCodeSupported = true;

  /// The one code checkout_email_verify accepts.
  String emailCode = '4321';

  /// Emails confirmed on this (fake) server: checkout_email_code answers confirmed for them without a code.
  final Set<String> confirmedEmails = {};

  /// Overrides the answers to checkout_email_code / checkout_email_verify (e.g. a 429 or 502).
  http.Response? emailCodeAnswer;
  http.Response? emailVerifyAnswer;

  /// When true, checkout_start refuses an email that was not confirmed (the server's require_email_code.flag).
  bool requireEmailCode = false;

  int emailCodeCalls = 0;
  int emailVerifyCalls = 0;
  Map<String, dynamic>? lastEmailCode;
  Map<String, dynamic>? lastEmailVerify;

  int plansCalls = 0;
  int restoreStartCalls = 0;
  int restoreConfirmCalls = 0;
  Map<String, dynamic>? lastRestoreStart;
  Map<String, dynamic>? lastRestoreConfirm;
  int startCalls = 0;
  int statusCalls = 0;
  int activateCalls = 0;
  Map<String, dynamic>? lastStart;
  final List<String> activatedCodes = [];

  static const licenseCode = 'PAID234567';

  http.Client get client => MockClient(_handle);

  http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

  Future<http.Response> _handle(http.Request request) async {
    if (offline) throw const SocketException('no internet');
    final action = request.url.queryParameters['action'];
    final Map<String, dynamic> body = request.body.isEmpty
        ? const {}
        : (jsonDecode(request.body) as Map).cast<String, dynamic>();
    switch (action) {
      case 'plans':
        plansCalls++;
        return _json({'success': true, 'purchasing_enabled': purchasingEnabled, 'currency': 'KES', 'plans': plans});
      case 'checkout_email_code':
        if (!emailCodeSupported) break;
        emailCodeCalls++;
        lastEmailCode = body;
        final codeAnswer = emailCodeAnswer;
        if (codeAnswer != null) return codeAnswer;
        final email = (body['email'] as String? ?? '').toLowerCase();
        if (confirmedEmails.contains(email)) {
          return _json({'success': true, 'confirmed': true, 'message': 'This email is already confirmed on this device.'});
        }
        return _json({
          'success': true,
          'confirmed': false,
          'message': 'We sent a 4-digit code to $email. Check your spam folder too.',
        });
      case 'checkout_email_verify':
        if (!emailCodeSupported) break;
        emailVerifyCalls++;
        lastEmailVerify = body;
        final verifyAnswer = emailVerifyAnswer;
        if (verifyAnswer != null) return verifyAnswer;
        if (body['code'] != emailCode) {
          return _json({
            'success': false,
            'message': 'That code is not right, or it has expired. Check the email, or send a new code.',
          }, 422);
        }
        confirmedEmails.add((body['email'] as String? ?? '').toLowerCase());
        return _json({'success': true, 'confirmed': true, 'message': 'Email confirmed.'});
      case 'checkout_start':
        startCalls++;
        lastStart = body;
        final answer = startAnswer;
        if (answer != null) return answer;
        if (requireEmailCode && !confirmedEmails.contains((body['email'] as String? ?? '').toLowerCase())) {
          return _json({'success': false, 'email_code_required': true, 'message': 'Confirm your email first.'}, 422);
        }
        final plan = plans.firstWhere((p) => p['id'] == body['plan_id'], orElse: () => plans.first);
        return _json({'success': true, 'reference': reference, 'authorization_url': paymentUrl, 'plan': plan});
      case 'checkout_status':
        statusCalls++;
        final next = statusScript.length > 1 ? statusScript.removeAt(0) : statusScript.first;
        if (next is Exception) throw next;
        if (next is http.Response) return next;
        return _json(next as Map<String, dynamic>);
      case 'restore_start':
        restoreStartCalls++;
        lastRestoreStart = body;
        return restoreStartAnswer ??
            _json({
              'success': true,
              'message': 'If a NexaPOS purchase was made with this email, a 6-digit code is on its way. Check your spam folder too.',
            });
      case 'restore_confirm':
        restoreConfirmCalls++;
        lastRestoreConfirm = body;
        final restoreAnswer = restoreConfirmAnswer;
        if (restoreAnswer != null) return restoreAnswer;
        if (body['code'] != restoreCode) {
          return _json({'success': false, 'message': 'That code is not right, or it has expired. Ask for a new one.'}, 422);
        }
        return _json({'success': true, 'code': restoredLicenseCode, 'moved': 2, 'claimed': 0, 'message': 'Your license is on this device.'});
      case 'activate':
        activateCalls++;
        activatedCodes.add(body['code'] as String? ?? '');
        return activateAnswer ??
            _json({'success': true, 'activation_token': 'a' * 64, 'valid_until': '2027-03-25 10:00:00'});
    }
    return _json({'success': false, 'message': 'Unknown action.'}, 404);
  }
}

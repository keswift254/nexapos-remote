import 'package:http/http.dart' as http;

import '../payments/platform_http_client.dart';
import '../../core/is_web.dart';

/// Central license API used by activation, renewal, and updates.
const licenseServerBaseUrl = 'https://license.nexapos.cc/index.php';

class LicenseException implements Exception {
  final String message;

  /// The HTTP status the server answered with, when it answered at all.
  final int? statusCode;
  const LicenseException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Distinguished from [LicenseException] so callers can treat "couldn't
/// reach the server" as "keep running on the cached activation" instead
/// of a hard denial - see LicenseService.backgroundVerify.
class LicenseOfflineException implements Exception {
  const LicenseOfflineException();
}

class ActivationResult {
  final String token;
  final DateTime? validUntil;

  /// The license server's own clock when it answered (its HTTP `Date`
  /// header) - real time that does not depend on this device's date.
  final DateTime? serverTime;

  /// A free trial (see [LicenseGateway.startTrial]) rather than a license.
  final bool trial;
  const ActivationResult({
    required this.token,
    this.validUntil,
    this.serverTime,
    this.trial = false,
  });
}

class VerificationResult {
  final bool valid;
  final DateTime? validUntil;
  final int authenticatorGeneration;

  /// See [ActivationResult.serverTime].
  final DateTime? serverTime;

  /// Whether the token is a free trial's. Null when the license server does
  /// not say (one from before the trial existed): then nothing is changed.
  final bool? trial;
  const VerificationResult({
    required this.valid,
    this.validUntil,
    this.authenticatorGeneration = 0,
    this.serverTime,
    this.trial,
  });
}

/// One thing a license can be bought as. The SERVER decides what plans exist,
/// what they cost and how long they last - the app only shows what it is told,
/// and the amount that is charged is never one it sends.
class PurchasePlan {
  final String id;
  final String label;
  final int months;

  /// Days on top of [months] - a short plan has 0 months and some days.
  final int days;
  final int amountKes;

  /// A temporary plan for trying the payment flow with a token amount. Shown with
  /// a "Test" mark and kept out of the "best value" comparison.
  final bool isTest;

  /// Pay once, never expires: no months or days at all.
  final bool lifetime;
  const PurchasePlan({
    required this.id,
    required this.label,
    required this.months,
    this.days = 0,
    required this.amountKes,
    this.isTest = false,
    this.lifetime = false,
  });

  static PurchasePlan? fromJson(Object? decoded) {
    if (decoded is! Map) return null;
    final id = decoded['id'];
    final label = decoded['label'];
    final months = decoded['months'];
    final rawDays = decoded['days'];
    final amount = decoded['amount_kes'];
    if (id is! String || id.isEmpty || label is! String) return null;
    final days = rawDays is num ? rawDays.toInt() : 0;
    final lifetime = decoded['lifetime'] == true;
    final monthCount = months is num ? months.toInt() : (lifetime ? 0 : null);
    if (monthCount == null || monthCount < 0 || days < 0) return null;
    // A plan lasts some months and/or days - or, if it is a lifetime plan, has no length.
    if (!lifetime && monthCount < 1 && days < 1) return null;
    if (amount is! num || amount < 1) return null;
    return PurchasePlan(
      id: id,
      label: label,
      months: monthCount,
      days: days,
      amountKes: amount.toInt(),
      isTest: decoded['test'] == true,
      lifetime: lifetime,
    );
  }
}

class PlanCatalog {
  /// False until the vendor's payment account is set up on the server: the
  /// plans are still listed, but cannot be paid for yet.
  final bool purchasingEnabled;
  final List<PurchasePlan> plans;
  const PlanCatalog({required this.purchasingEnabled, required this.plans});
}

/// What starting a purchase gives back: where the customer pays, and the
/// reference the app then asks about.
class CheckoutStart {
  final String reference;
  final Uri paymentUrl;
  final PurchasePlan? plan;
  const CheckoutStart({
    required this.reference,
    required this.paymentUrl,
    this.plan,
  });
}

enum PurchaseState { pending, issued, failed }

class PurchaseStatus {
  final PurchaseState state;

  /// The license key, once [state] is issued.
  final String? code;
  final String? message;
  const PurchaseStatus({required this.state, this.code, this.message});
}

/// license_keys.valid_until is a MySQL TIMESTAMP string ("2026-09-22
/// 17:44:05", written via UTC_TIMESTAMP()) with no zone marker - handing
/// that straight to DateTime.parse would interpret it in the device's
/// LOCAL timezone, not UTC (the same class of bug the server side hit
/// once already with strtotime(), see index.php's activate() comment).
/// Mirrors generator.html's identical fix: force a 'Z' onto it.
DateTime? _parseUtc(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.parse('${raw.replaceFirst(' ', 'T')}Z');
}

/// Talks to nexapos_license's activate/verify endpoints. Reuses
/// platform_http_client's request/timeout/JSON-decoding plumbing (the
/// same helper PlatformOnboardingGateway uses) rather than
/// reimplementing it - that file already got the Socket-timeout and
/// malformed-JSON edge cases right once; only the exception types are
/// translated at this boundary so callers don't have to catch
/// Paystack-named exceptions from licensing code.
class LicenseGateway {
  final http.Client _client;

  LicenseGateway([http.Client? client]) : _client = client ?? http.Client();

  Future<ActivationResult> activate({
    required String baseUrl,
    required String code,
    required String deviceId,
  }) async {
    DateTime? serverTime;
    final response = await _call(
      'POST',
      'activate',
      baseUrl,
      body: {'code': code, 'device_id': deviceId},
      onServerTime: (t) => serverTime = t,
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(
          response,
          'Could not activate this license key.',
        ),
      );
    }
    final token = (response['activation_token'] as String? ?? '').trim();
    if (token.isEmpty) {
      throw const LicenseException(
        'The license server did not return an activation token.',
      );
    }
    return ActivationResult(
      token: token,
      validUntil: _parseUtc(response['valid_until']),
      serverTime: serverTime,
    );
  }

  Future<VerificationResult> verify({
    required String baseUrl,
    required String activationToken,
  }) async {
    DateTime? serverTime;
    final response = await _call(
      'POST',
      'verify',
      baseUrl,
      bearerToken: activationToken,
      onServerTime: (t) => serverTime = t,
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not verify this license.'),
      );
    }
    return VerificationResult(
      valid: response['valid'] == true,
      validUntil: _parseUtc(response['valid_until']),
      authenticatorGeneration: response['authenticator_generation'] is int
          ? response['authenticator_generation'] as int
          : 0,
      serverTime: serverTime,
      trial: response.containsKey('trial') ? response['trial'] == true : null,
    );
  }

  /// The free trial (owner, 2026-12-04): a few hours of NexaPOS, once per
  /// device. Answers like [activate] - a token and the end - because a trial IS
  /// a license key on the server, bound to this device. [machineKey] (see
  /// TrialDeviceFingerprint) lets the server recognise the same phone or PC
  /// under a new device ID. A refusal (already used, licensed before, too
  /// many from this connection) throws [LicenseException] with the server's
  /// own words, which are meant to be shown as they are.
  Future<ActivationResult> startTrial({
    required String baseUrl,
    required String deviceId,
    String? machineKey,
    required String platform,
  }) async {
    DateTime? serverTime;
    final response = await _call(
      'POST',
      'start_trial',
      baseUrl,
      body: {
        'device_id': deviceId,
        'machine_key': ?machineKey,
        'platform': platform,
      },
      onServerTime: (t) => serverTime = t,
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not start the free trial.'),
      );
    }
    final token = (response['activation_token'] as String? ?? '').trim();
    final validUntil = _parseUtc(response['valid_until']);
    // A trial always ends: one without an end date would be a license that never expires.
    if (token.isEmpty || validUntil == null) {
      throw const LicenseException(
        'The license server did not start the free trial. Try again.',
      );
    }
    return ActivationResult(
      token: token,
      validUntil: validUntil,
      serverTime: serverTime,
      trial: true,
    );
  }

  /// What is for sale. Public and read-only; needs no device or key. Asks for
  /// format 2 (`v=2`): plans that last days rather than months, and the mark on a
  /// test plan. Without it the server describes such a plan the way an older app
  /// understands it.
  Future<PlanCatalog> fetchPlans({required String baseUrl}) async {
    final response = await _call(
      'GET',
      'plans',
      baseUrl,
      // Plans are operator-controlled live data; a CDN or browser must not
      // reuse an earlier response after a generator.html edit.
      queryParameters: {
        'v': '2',
        '_': DateTime.now().microsecondsSinceEpoch.toString(),
      },
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not load the plans.'),
      );
    }
    final plans = <PurchasePlan>[
      for (final raw in (response['plans'] as List? ?? const []))
        ?PurchasePlan.fromJson(raw),
    ];
    return PlanCatalog(
      purchasingEnabled: response['purchasing_enabled'] == true,
      plans: plans,
    );
  }

  /// Asks the server for a checkout page for [planId]. The server works out the
  /// price; the app only says which plan, for which device, and where the
  /// receipt goes.
  Future<CheckoutStart> startCheckout({
    required String baseUrl,
    required String deviceId,
    required String planId,
    required String email,
  }) async {
    final response = await _call(
      'POST',
      'checkout_start',
      baseUrl,
      body: {
        'device_id': deviceId,
        'plan_id': planId,
        'email': email,
        // The server only accepts these two symbolic targets; it never trusts
        // a client-provided redirect URL. Native returns through the registered
        // nexapos:// scheme, while web returns to nexapos.cc/app/.
        'return_target': isWeb ? 'web' : 'native',
      },
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not start the payment.'),
      );
    }
    final reference = (response['reference'] as String? ?? '').trim();
    final url = Uri.tryParse((response['authorization_url'] as String? ?? '').trim());
    // Only ever a secure page: this is where a person is about to type card or
    // M-Pesa details.
    if (reference.isEmpty || url == null || url.scheme != 'https' || url.host.isEmpty) {
      throw const LicenseException(
        'The payment page could not be opened. Try again, or contact NexaPOS.',
      );
    }
    return CheckoutStart(
      reference: reference,
      paymentUrl: url,
      plan: PurchasePlan.fromJson(response['plan']),
    );
  }

  /// Before paying (2.1.8): emails a 4-digit code to [email], so the receipt and the license go to an address the
  /// customer really reads. Answers [EmailCodeReply.confirmed] without mailing when nothing needs checking.
  Future<EmailCodeReply> sendCheckoutEmailCode({
    required String baseUrl,
    required String deviceId,
    required String email,
  }) async {
    final Map<String, dynamic> response;
    try {
      response = await _call(
        'POST',
        'checkout_email_code',
        baseUrl,
        body: {'device_id': deviceId, 'email': email},
      );
    } on LicenseException catch (e) {
      // A server that has not been updated yet does not know the step - and does not ask for it at checkout_start
      // either, so paying goes on exactly as before 2.1.8.
      if (e.statusCode == 404) return const EmailCodeReply(confirmed: true);
      rethrow;
    }
    if (response['success'] != true) {
      throw LicenseException(platformResponseMessage(response, 'Could not send the code.'));
    }
    return EmailCodeReply(
      confirmed: response['confirmed'] == true,
      message: (response['message'] as String? ?? '').trim(),
    );
  }

  /// Checks the 4-digit code the customer typed. Throws [LicenseException] in the server's words when it is wrong.
  Future<void> verifyCheckoutEmailCode({
    required String baseUrl,
    required String deviceId,
    required String email,
    required String code,
  }) async {
    final response = await _call(
      'POST',
      'checkout_email_verify',
      baseUrl,
      body: {'device_id': deviceId, 'email': email, 'code': code},
    );
    if (response['success'] != true || response['confirmed'] != true) {
      throw LicenseException(platformResponseMessage(response, 'That code is not right.'));
    }
  }

  /// Has this purchase been paid for? Once it has, the license key comes back
  /// here (the same key every time it is asked).
  Future<PurchaseStatus> checkoutStatus({
    required String baseUrl,
    required String reference,
    required String deviceId,
  }) async {
    final response = await _call(
      'POST',
      'checkout_status',
      baseUrl,
      body: {'reference': reference, 'device_id': deviceId},
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not check the payment.'),
      );
    }
    final code = (response['code'] as String? ?? '').trim();
    switch (response['status']) {
      case 'issued':
        if (code.isEmpty) {
          throw const LicenseException('The server did not send the license key.');
        }
        return PurchaseStatus(state: PurchaseState.issued, code: code);
      case 'failed':
        return PurchaseStatus(
          state: PurchaseState.failed,
          message: response['message'] as String?,
        );
      default:
        return const PurchaseStatus(state: PurchaseState.pending);
    }
  }

  /// Restoring after a reinstall, step 1: the server emails a 6-digit code to the
  /// address the license was bought with. Returns the server's own words - the same
  /// whether or not that address ever bought anything, on purpose.
  Future<String> restoreStart({
    required String baseUrl,
    required String deviceId,
    required String email,
  }) async {
    final response = await _call(
      'POST',
      'restore_start',
      baseUrl,
      body: {'device_id': deviceId, 'email': email},
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not send the code.'),
      );
    }
    return (response['message'] as String? ?? '').trim();
  }

  /// Step 2: the code from the email. When it is right the server moves the
  /// license bought with that email onto this device and returns its key, which
  /// the caller then activates the ordinary way.
  Future<String> restoreConfirm({
    required String baseUrl,
    required String deviceId,
    required String email,
    required String code,
  }) async {
    final response = await _call(
      'POST',
      'restore_confirm',
      baseUrl,
      body: {'device_id': deviceId, 'email': email, 'code': code},
    );
    if (response['success'] != true) {
      throw LicenseException(
        platformResponseMessage(response, 'Could not restore your license.'),
      );
    }
    final license = (response['code'] as String? ?? '').trim();
    if (license.isEmpty) {
      throw const LicenseException('The server did not send the license key.');
    }
    return license;
  }

  Future<void> redeemSupport({
    required String baseUrl,
    required String activationToken,
    required String deviceId,
    required String password,
  }) async {
    final response = await _call(
      'POST',
      'redeem_support_access',
      baseUrl,
      bearerToken: activationToken,
      body: {'device_id': deviceId, 'password': password},
    );
    if (response['success'] != true) {
      throw const LicenseException('Support access was not authorized.');
    }
  }

  Future<Map<String, dynamic>> _call(
    String method,
    String action,
    String baseUrl, {
    String? bearerToken,
    Map<String, dynamic>? body,
    Map<String, String>? queryParameters,
    void Function(DateTime serverTime)? onServerTime,
  }) async {
    try {
      return await platformRequest(
        _client,
        method,
        action,
        baseUrl,
        apiKey: bearerToken,
        body: body,
        queryParameters: queryParameters,
        onServerTime: onServerTime,
      );
    } on PaystackOfflineException {
      throw const LicenseOfflineException();
    } on PaystackException catch (e) {
      throw LicenseException(e.message, statusCode: e.statusCode);
    }
  }
}

/// The answer to "email me a code" before paying (2.1.8).
class EmailCodeReply {
  /// True when no code is needed: this email was confirmed on this device in the last day, or the server does not ask
  /// for codes yet (a server from before 2.1.8, which answers "Unknown action.").
  final bool confirmed;

  /// The server's own words ("We sent a 4-digit code to ...").
  final String message;
  const EmailCodeReply({required this.confirmed, this.message = ''});
}

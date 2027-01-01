import 'package:http/http.dart' as http;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/is_web.dart';
import 'platform_http_client.dart';

part 'platform_onboarding_gateway.g.dart';

@Riverpod(keepAlive: true)
PlatformOnboardingGateway platformOnboardingGateway(Ref ref) =>
    PlatformOnboardingGateway();

class DeviceRegistration {
  final String apiKey;
  const DeviceRegistration(this.apiKey);
}

class LanSyncCredentials {
  final int shopId;
  final String deviceId;
  final String secret;

  const LanSyncCredentials({
    required this.shopId,
    required this.deviceId,
    required this.secret,
  });
}

class RegistrationLookup {
  final String deviceLabel;
  final String businessName;
  final bool isDisabled;
  // True for the device that founded its own shop by activating a license key - it is
  // unlocked by that key again, never by reconnecting/joining (see DeviceReconnectService).
  final bool isOwner;
  const RegistrationLookup({
    required this.deviceLabel,
    required this.businessName,
    required this.isDisabled,
    required this.isOwner,
  });
}

class InviteResult {
  final String code;
  final String expiresAt;
  const InviteResult({required this.code, required this.expiresAt});
}

/// Whether this shop can be signed in to on a new device with its email (2.1.28; on by default with an emailed code
/// since 2.1.30), as the shop's main device sees it.
class ShopSigninStatus {
  final bool enabled;
  final String email;

  /// A code sent to [email] proved it (or it is the email the shop's license was bought with). 2.1.28/2.1.29 set it
  /// without one.
  final bool emailConfirmed;

  /// Signing in needs the administrator's authenticator code as well as the emailed one.
  final bool authenticator;

  /// No email is set yet: the dashboard asks an administrator for one.
  final bool needsEmail;

  /// The email the shop's license was bought with, offered when no code has proved it yet.
  final String suggestedEmail;

  const ShopSigninStatus({
    required this.enabled,
    this.email = '',
    this.emailConfirmed = false,
    this.authenticator = false,
    this.needsEmail = false,
    this.suggestedEmail = '',
  });

  factory ShopSigninStatus.fromJson(Map<String, dynamic> json) => ShopSigninStatus(
    enabled: json['enabled'] == true,
    email: (json['email'] as String? ?? '').trim(),
    emailConfirmed: json['email_confirmed'] == true,
    authenticator: json['authenticator'] == true,
    needsEmail: json['needs_email'] == true,
    suggestedEmail: (json['suggested_email'] as String? ?? '').trim(),
  );
}

/// Why a sign-in on a new device needs one more step (the server's `reason`).
const shopSigninAuthenticatorRequired = 'authenticator_required';

/// A new device signed in to its shop: the shop it joined and, for an installed app, a one-time grant to become the
/// shop's main device (valid [grantHours]), with which device is the main device now.
class ShopSigninJoin {
  final int shopId;
  final String? primaryToken;
  final int grantHours;
  final String primaryLabel;
  final DateTime? primaryLastSeen;
  const ShopSigninJoin({
    required this.shopId,
    this.primaryToken,
    this.grantHours = 24,
    this.primaryLabel = '',
    this.primaryLastSeen,
  });
}

class DashboardCode {
  final String code;
  final String madeAt;
  const DashboardCode({required this.code, required this.madeAt});
}

/// Whether the shop has an unused owner dashboard code (the server keeps only a hash, so never the code itself).
class DashboardCodeStatus {
  final bool waiting;
  final String madeAt;
  final String lastUsedAt;
  const DashboardCodeStatus({
    required this.waiting,
    required this.madeAt,
    required this.lastUsedAt,
  });
}

class SettlementResult {
  final String subaccountCode;
  final bool isVerified;
  final String accountName;

  const SettlementResult({
    required this.subaccountCode,
    required this.isVerified,
    required this.accountName,
  });
}

/// What the shop's main device last told the platform about the shop's license -
/// see LicenseService.reportShopLicense. Every device of the shop sees it in
/// [ClientStatus.license], which is how a joined device follows the main device's
/// license over the internet.
class ShopLicense {
  const ShopLicense({
    required this.state,
    this.validUntil,
    this.neverExpires = false,
    this.checkedAt,
  });

  /// 'active', 'expired' or 'revoked'.
  final String state;

  /// End of the license (UTC); null with [neverExpires], or when it has ended.
  final DateTime? validUntil;
  final bool neverExpires;

  /// When the license server last vouched for this state (ms since 1970, by its
  /// clock): what puts two reports in order.
  final int? checkedAt;

  static ShopLicense? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final state = raw['state'];
    if (state is! String || state.isEmpty) return null;
    final checkedAt = raw['checked_at'];
    return ShopLicense(
      state: state,
      validUntil: DateTime.tryParse(raw['valid_until'] as String? ?? ''),
      neverExpires: raw['never_expires'] == true,
      checkedAt: checkedAt is num ? checkedAt.toInt() : null,
    );
  }
}

class ClientStatus {
  final int shopId;
  final String status;
  final String businessName;
  final String settlementType;
  final String bankCode;
  final String accountNumber;
  final String accountName;
  final String subaccountCode;
  final bool isVerified;
  // False for any device that joined this shop via an invite code -
  // only the device that originally registered/founded the shop can
  // change settlement details (see nexapos_platform's
  // save_settlement_details, which enforces this server-side
  // regardless of what the UI does with this flag - this is purely so
  // the app can show/disable the form up front instead of a non-owner
  // device filling it in and only then hitting a 403).
  final bool isOwner;

  /// The shop's license as its main device reported it; null when it never has
  /// (or the server predates this).
  final ShopLicense? license;

  /// The platform's own clock when it answered - what [license]'s end date is
  /// counted against, so this device's date and time do not matter.
  final DateTime? serverTime;

  const ClientStatus({
    this.shopId = 0,
    required this.status,
    required this.businessName,
    required this.settlementType,
    required this.bankCode,
    required this.accountNumber,
    required this.accountName,
    required this.subaccountCode,
    required this.isVerified,
    required this.isOwner,
    this.license,
    this.serverTime,
  });

  bool get isSettled => subaccountCode.isNotEmpty;
}

class DeviceInfo {
  final int id;
  final String deviceLabel;
  final bool isOwner;
  final String channel;
  final String status;
  // Null only for a device that registered but has never made a second
  // authenticated call yet (the one that actually stamps last_seen_at
  // server-side) - see clients.last_seen_at's own schema comment.
  final DateTime? lastSeenAt;

  const DeviceInfo({
    required this.id,
    required this.deviceLabel,
    required this.isOwner,
    required this.channel,
    required this.status,
    required this.lastSeenAt,
  });

  bool get isDisabled => status == 'disabled';

  // Mirrors dashboard.html's ONLINE_WINDOW_MS - a device counts as
  // online if it authenticated within the last 5 minutes, since every
  // authenticated call (sync included) stamps last_seen_at.
  bool get isOnline =>
      !isDisabled &&
      lastSeenAt != null &&
      DateTime.now().toUtc().difference(lastSeenAt!) <
          const Duration(minutes: 5);
}

class BankOption {
  final String name;
  final String code;
  final String type;

  const BankOption({
    required this.name,
    required this.code,
    required this.type,
  });

  // Paystack Kenya uses both 'mobile_money' (M-PESA, Airtel Money,
  // Telkom T-Kash) and 'mobile_money_business' (M-PESA Paybill/Till) -
  // confirmed against the live bank list, not assumed - a shop settling
  // to a Till number needs to appear under the M-Pesa toggle too.
  bool get isMobileMoney => type.startsWith('mobile_money');
}

/// Setup-time calls to the payments-platform backend - registering this
/// device and saving its settlement details - kept separate from
/// PaystackGateway (checkout-time calls) since they're a different
/// concern with a different lifecycle, even though both share the same
/// low-level HTTP plumbing (see platform_http_client.dart).
class PlatformOnboardingGateway {
  final http.Client _client;

  PlatformOnboardingGateway([http.Client? client])
    : _client = client ?? http.Client();

  /// Native-only. The server rejects browser-channel credentials even if a
  /// caller manually invokes this endpoint from web code.
  Future<LanSyncCredentials> getLanSyncCredentials({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'GET',
      'lan_sync_credentials',
      baseUrl,
      apiKey: apiKey,
    );
    final secret = (response['secret'] as String? ?? '').trim();
    if (response['success'] != true || secret.isEmpty) {
      throw PaystackException(
        platformResponseMessage(
          response,
          'Could not load LAN sync credentials.',
        ),
      );
    }
    return LanSyncCredentials(
      shopId: (response['shop_id'] as num? ?? 0).toInt(),
      deviceId: (response['device_id'] as String? ?? '').trim(),
      secret: secret,
    );
  }

  Future<DeviceRegistration> registerDevice({
    required String baseUrl,
    required String deviceId,
    required String deviceLabel,
    required String registrationSecret,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'register_device',
      baseUrl,
      body: {
        'device_id': deviceId,
        'device_label': deviceLabel,
        'registration_secret': registrationSecret,
        // Stamped once, server-side, forever - see clients.channel's own
        // schema comment. isWeb is a genuine compile-time platform
        // constant (which branch of a conditional import got compiled
        // in), not a runtime flag - there is no legitimate way for a
        // native build to send 'browser' or vice versa.
        'channel': isWeb ? 'browser' : 'native',
      },
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not register this device.'),
      );
    }
    final apiKey = (response['api_key'] as String? ?? '').trim();
    if (apiKey.isEmpty) {
      throw const PaystackException(
        'The payments server did not return an API key.',
      );
    }
    return DeviceRegistration(apiKey);
  }

  /// Read-only - lets the registration screen show what this device is
  /// already registered as (label, shop) before the user types anything,
  /// instead of only finding out via registerDevice's 409. Returns null
  /// for "not registered" rather than throwing, since that's the normal,
  /// expected outcome for a genuinely new device, not an error -
  /// registration_lookup answers that with a 404, and platformRequest
  /// itself throws PaystackException for any >=400 response before this
  /// ever sees the body, so that's what's actually caught here.
  Future<RegistrationLookup?> lookupRegistration({
    required String baseUrl,
    required String deviceId,
    required String registrationSecret,
  }) async {
    final Map<String, dynamic> response;
    try {
      response = await platformRequest(
        _client,
        'POST',
        'registration_lookup',
        baseUrl,
        body: {
          'device_id': deviceId,
          'registration_secret': registrationSecret,
        },
      );
    } on PaystackException {
      return null;
    }
    return RegistrationLookup(
      deviceLabel: (response['device_label'] as String? ?? '').trim(),
      businessName: (response['business_name'] as String? ?? '').trim(),
      isDisabled: response['is_disabled'] == true,
      // Older servers that haven't deployed this field yet answer null; treating that
      // as "not owner" only ever shows the Reconnect button too eagerly, which
      // DeviceReconnectService/register_device+client_status still catch and refuse.
      isOwner: response['is_owner'] == true,
    );
  }

  /// Lets an already-registered device join an existing shop's sync
  /// group via a code generated on another device (see [generateInvite]).
  Future<void> joinShop({
    required String baseUrl,
    required String apiKey,
    required String inviteCode,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'join_shop',
      baseUrl,
      apiKey: apiKey,
      body: {'invite_code': inviteCode},
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not join that shop.'),
      );
    }
  }

  /// Detaches this device from its current shop and hands back a brand
  /// new, empty one it owns - the server-side half of "leave a shop".
  /// api_key stays valid (same device, same credential, just a
  /// different shop_id now) - the caller is responsible for wiping this
  /// device's own local business data and sync cursors to match, since
  /// none of that is meaningful against the new shop_id either.
  Future<void> leaveShop({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'leave_shop',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not leave that shop.'),
      );
    }
  }

  /// Generates a short-lived code another device can redeem via
  /// [joinShop] to join this device's shop.
  Future<InviteResult> generateInvite({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'generate_invite',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not generate an invite code.'),
      );
    }
    return InviteResult(
      code: (response['code'] as String? ?? '').trim(),
      expiresAt: (response['expires_at'] as String? ?? '').trim(),
    );
  }

  /// Makes the shop's owner dashboard code (primary device only): typed on nexapos.cc/dashboard to link this shop.
  /// It never expires and works once; making a new one cancels the unused one. Shown once: the server keeps a hash.
  Future<DashboardCode> makeDashboardCode({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'dashboard_link_code',
      baseUrl,
      apiKey: apiKey,
      body: const {},
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not make the owner dashboard code.'),
      );
    }
    return DashboardCode(
      code: (response['code'] as String? ?? '').trim(),
      madeAt: (response['made_at'] as String? ?? '').trim(),
    );
  }

  /// Whether signing in on a new device with the shop's email is on (main device only). Asking is also what switches
  /// it on for a shop that paid (the shop's server takes the email the license was bought with).
  Future<ShopSigninStatus> shopSigninStatus({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(_client, 'GET', 'shop_signin', baseUrl, apiKey: apiKey);
    return _signinStatus(response, 'Could not check signing in on new devices.');
  }

  ShopSigninStatus _signinStatus(Map<String, dynamic> response, String fallback) {
    if (response['success'] != true) {
      throw PaystackException(platformResponseMessage(response, fallback));
    }
    return ShopSigninStatus.fromJson(response);
  }

  /// Sends a code to [email] to confirm it as the shop's email. [userId] and [password] are the administrator's own:
  /// the shop's server checks them. Returns how many minutes the code works.
  Future<int> startShopSigninEmail({
    required String baseUrl,
    required String apiKey,
    required String email,
    required String userId,
    required String password,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_email_start',
      baseUrl,
      apiKey: apiKey,
      body: {'email': email.trim(), 'user_id': userId, 'password': password},
    );
    if (response['success'] != true) {
      throw PaystackException(platformResponseMessage(response, 'Could not send the code.'));
    }
    return response['minutes'] is num ? (response['minutes'] as num).toInt() : 15;
  }

  /// The emailed [code] sets [email] as the shop's email and turns sign-in on. With [secret] (the administrator's
  /// authenticator key) and a current [secretCode] from it, signing in needs that authenticator's code too.
  Future<ShopSigninStatus> confirmShopSigninEmail({
    required String baseUrl,
    required String apiKey,
    required String email,
    required String code,
    String? secret,
    String? secretCode,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_email_confirm',
      baseUrl,
      apiKey: apiKey,
      body: {
        'email': email.trim(),
        'code': code.trim(),
        'secret': ?secret,
        if (secret != null) 'secret_code': secretCode ?? '',
      },
    );
    return _signinStatus(response, 'Could not confirm the email.');
  }

  /// Adds the administrator's authenticator ([secret], proved by a current [code]), or removes it ([secret] null).
  Future<ShopSigninStatus> setShopSigninAuthenticator({
    required String baseUrl,
    required String apiKey,
    required String userId,
    required String password,
    String? secret,
    String? code,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_authenticator',
      baseUrl,
      apiKey: apiKey,
      body: {
        'user_id': userId,
        'password': password,
        if (secret == null) 'remove': true else ...{'secret': secret, 'code': code ?? ''},
      },
    );
    return _signinStatus(response, 'Could not change the authenticator.');
  }

  /// Turns it off (the email is kept) or back on.
  Future<ShopSigninStatus> switchShopSignin({
    required String baseUrl,
    required String apiKey,
    required bool on,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin',
      baseUrl,
      apiKey: apiKey,
      body: {'enabled': on},
    );
    return _signinStatus(response, on ? 'Could not turn on signing in on new devices.' : 'Could not turn off signing in on new devices.');
  }

  /// This (newly registered) device asks for a sign-in code to [email]. The answer is the same whether or not a shop
  /// uses that email; returns the server's words.
  Future<String> requestShopSigninCode({
    required String baseUrl,
    required String apiKey,
    required String email,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_code',
      baseUrl,
      apiKey: apiKey,
      body: {'email': email.trim()},
    );
    if (response['success'] != true) {
      throw PaystackException(platformResponseMessage(response, 'Could not send the code.'));
    }
    return platformResponseMessage(response, 'If this email is set up for signing in, a code has been sent to it.');
  }

  /// This (newly registered) device signs in to its shop with the shop's email and the code emailed to it ([emailCode])
  /// and, when the shop has one, the administrator's authenticator [code] (a 422 with reason
  /// [shopSigninAuthenticatorRequired] asks for it).
  Future<ShopSigninJoin> shopSigninJoin({
    required String baseUrl,
    required String apiKey,
    required String email,
    required String emailCode,
    String code = '',
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_join',
      baseUrl,
      apiKey: apiKey,
      body: {
        'email': email.trim(),
        'email_code': emailCode.trim(),
        if (code.trim().isNotEmpty) 'code': code.trim(),
      },
    );
    if (response['success'] != true) {
      throw PaystackException(platformResponseMessage(response, 'Could not sign in to the shop.'));
    }
    final primary = response['primary'];
    final token = response['primary_token'];
    return ShopSigninJoin(
      shopId: response['shop_id'] is num ? (response['shop_id'] as num).toInt() : 0,
      primaryToken: token is String && token.isNotEmpty ? token : null,
      grantHours: response['grant_hours'] is num ? (response['grant_hours'] as num).toInt() : 24,
      primaryLabel: primary is Map ? (primary['label'] as String? ?? '').trim() : '',
      primaryLastSeen: primary is Map ? parsePlatformUtc(primary['last_seen_at']) : null,
    );
  }

  /// With the grant from [shopSigninJoin], this device becomes the shop's main device; the former main device leaves
  /// the shop. Returns the names of the devices that left.
  Future<List<String>> takePrimaryWithSignin({
    required String baseUrl,
    required String apiKey,
    required String token,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'shop_signin_take_primary',
      baseUrl,
      apiKey: apiKey,
      body: {'token': token},
    );
    if (response['success'] != true) {
      throw PaystackException(platformResponseMessage(response, 'Could not make this the main device.'));
    }
    return ((response['removed'] as List?) ?? const []).whereType<String>().toList();
  }

  /// Whether an unused owner dashboard code is waiting (so making a new one would cancel it).
  Future<DashboardCodeStatus> dashboardCodeStatus({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'GET',
      'dashboard_link_code',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not check the owner dashboard code.'),
      );
    }
    return DashboardCodeStatus(
      waiting: response['waiting'] == true,
      madeAt: (response['made_at'] as String? ?? '').trim(),
      lastUsedAt: (response['last_used_at'] as String? ?? '').trim(),
    );
  }

  /// Creates the subaccount the first time, and transparently updates it
  /// on every later call (the backend decides which, based on whether
  /// this device already has a subaccount_code) - so this same method
  /// backs both the initial setup form and letting a client freely edit
  /// their settlement details afterward.
  Future<SettlementResult> saveSettlementDetails({
    required String baseUrl,
    required String apiKey,
    required String businessName,
    required String settlementType,
    required String bankCode,
    required String accountNumber,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'save_settlement_details',
      baseUrl,
      apiKey: apiKey,
      body: {
        'business_name': businessName,
        'settlement_type': settlementType,
        'bank_code': bankCode,
        'account_number': accountNumber,
      },
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not save settlement details.'),
      );
    }
    return SettlementResult(
      subaccountCode: (response['subaccount_code'] as String? ?? '').trim(),
      isVerified: response['is_verified'] == true,
      accountName: (response['account_name'] as String? ?? '').trim(),
    );
  }

  /// The source of truth for "is this device settled yet, and with
  /// what" - the phone never caches this itself (see PaystackCredentials
  /// for why that's deliberate: it would drift from whatever the
  /// operator or a dashboard edit changed server-side).
  Future<ClientStatus> getClientStatus({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'GET',
      'client_status',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(
          response,
          'Could not load your payment settings.',
        ),
      );
    }
    return ClientStatus(
      shopId: (response['shop_id'] as num? ?? 0).toInt(),
      status: (response['status'] as String? ?? '').trim(),
      businessName: (response['business_name'] as String? ?? '').trim(),
      settlementType: (response['settlement_type'] as String? ?? '').trim(),
      bankCode: (response['bank_code'] as String? ?? '').trim(),
      accountNumber: (response['account_number'] as String? ?? '').trim(),
      accountName: (response['account_name'] as String? ?? '').trim(),
      subaccountCode: (response['subaccount_code'] as String? ?? '').trim(),
      isVerified: response['is_verified'] == true,
      // Defaults true for a server that predates this field, matching
      // the pre-existing behavior (every device could change
      // settlement) rather than silently locking out real shops on an
      // old backend that hasn't deployed the is_owner column yet.
      isOwner: response['is_owner'] == null || response['is_owner'] == true,
      license: ShopLicense.fromJson(response['license']),
      serverTime: DateTime.tryParse(response['server_time'] as String? ?? ''),
    );
  }

  /// The shop's main device tells the platform what its license is, so the
  /// shop's other devices can follow it. Refused (403) for any other device.
  /// [checkedAt] is when the license server vouched for this, by its own clock.
  Future<void> reportShopLicense({
    required String baseUrl,
    required String apiKey,
    required String state,
    DateTime? validUntil,
    int? checkedAt,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'report_shop_license',
      baseUrl,
      apiKey: apiKey,
      body: {
        'state': state,
        'valid_until': validUntil?.toUtc().toIso8601String(),
        'checked_at': ?checkedAt,
      },
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not report the license.'),
      );
    }
  }

  /// Owner-only server-side (see save_settlement_details' sibling check
  /// in index.php's list_devices) - lets the shop's founding device see
  /// every device currently able to sync its data, as the basis for
  /// [revokeDevice].
  Future<List<DeviceInfo>> listDevices({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'GET',
      'list_devices',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not load devices.'),
      );
    }
    final devices = (response['devices'] as List?) ?? const [];
    return devices
        .whereType<Map>()
        // Keep revoked clients in the server's audit history, not in the
        // shop's actionable device list. Older servers may still return them.
        .where((device) => device['status'] != 'disabled')
        .map(
          (device) => DeviceInfo(
            // MySQL/PHP may serialize an integer ID as either a JSON number
            // or a decimal string. A single string must not blank the list.
            id: switch (device['id']) {
              num value => value.toInt(),
              String value => int.tryParse(value) ?? 0,
              _ => 0,
            },
            deviceLabel: (device['device_label'] as String? ?? '').trim(),
            // PDO can encode a MySQL TINYINT as 1 or "1", not just true.
            // Missing this conversion made the primary device look revokable.
            isOwner:
                device['is_owner'] == true ||
                device['is_owner'] == 1 ||
                device['is_owner'] == '1',
            channel: (device['channel'] as String? ?? '').trim(),
            status: (device['status'] as String? ?? '').trim(),
            // MySQL's TIMESTAMP comes back as a naive "YYYY-MM-DD
            // HH:MM:SS" string with no zone suffix - it's UTC (the
            // column has no app-level timezone handling), so DateTime
            // must be told that explicitly or it parses as local time.
            lastSeenAt: (device['last_seen_at'] as String?) == null
                ? null
                : DateTime.tryParse(
                    '${(device['last_seen_at'] as String).replaceFirst(' ', 'T')}Z',
                  ),
          ),
        )
        .toList();
  }

  /// Cuts the target device off immediately - the server enforces
  /// `status != 'disabled'` on every authenticated call it makes from
  /// here on (Auth::requireClient), not just future sync attempts.
  /// There's no way back from this via the API on purpose (see
  /// revoke_device's own comment) - a device that needs to rejoin does
  /// so as a fresh registration + a new invite code.
  Future<void> revokeDevice({
    required String baseUrl,
    required String apiKey,
    required int clientId,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'revoke_device',
      baseUrl,
      apiKey: apiKey,
      body: {'client_id': clientId},
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not revoke that device.'),
      );
    }
  }

  Future<void> transferPrimaryDevice({
    required String baseUrl,
    required String apiKey,
    required int clientId,
  }) async {
    final response = await platformRequest(
      _client,
      'POST',
      'transfer_primary_device',
      baseUrl,
      apiKey: apiKey,
      body: {'client_id': clientId},
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(
          response,
          'Could not transfer the primary device.',
        ),
      );
    }
  }

  Future<List<BankOption>> listBanks({
    required String baseUrl,
    required String apiKey,
  }) async {
    final response = await platformRequest(
      _client,
      'GET',
      'list_banks',
      baseUrl,
      apiKey: apiKey,
    );
    if (response['success'] != true) {
      throw PaystackException(
        platformResponseMessage(response, 'Could not load the bank list.'),
      );
    }
    final banks = (response['banks'] as List?) ?? const [];
    return banks
        .whereType<Map>()
        .map(
          (bank) => BankOption(
            name: (bank['name'] as String? ?? '').trim(),
            code: (bank['code'] as String? ?? '').trim(),
            type: (bank['type'] as String? ?? '').trim(),
          ),
        )
        .toList();
  }
}

/// A platform MySQL DATETIME ("2026-12-30 08:00:00", always UTC) or ISO string; null when missing or unreadable.
DateTime? parsePlatformUtc(Object? value) {
  if (value is! String || value.trim().isEmpty) return null;
  final text = value.trim();
  final iso = text.contains('T') ? text : '${text.replaceFirst(' ', 'T')}Z';
  return DateTime.tryParse(iso)?.toUtc();
}

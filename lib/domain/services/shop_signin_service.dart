import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/secure_storage_provider.dart';
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../entities/paystack_credentials.dart';
import 'paystack_credentials_service.dart';
import 'sensitive_action_service.dart';

/// Sign in on a new device with the shop's email and authenticator code (2.1.28). Owner, 2026-12-30: "instead of
/// having to go to the main device and changing the transfer ... a login using email and authenticator code (on a new
/// device) will transfer the data and you'll be asked if you want to change the primary device to that current one".
///
///  - The shop's MAIN device turns it on once (Sync & Invites): an email address plus the authenticator key its
///    administrator already uses (so there is no second authenticator entry), kept encrypted on the shop's server.
///  - A NEW device signs in on the join screen with that email and a current code: it joins the shop like an invite
///    code does and its data downloads. An installed app also gets a one-time grant (24 hours) to become the main
///    device, kept here as the [ShopSigninOffer] until it is used or turned down.
///  - Once the data is here, the sign-in screen asks "Make this the main device?": yes makes it the main device, the
///    former main device leaves the shop (it goes back to the payments page), and the paid license is moved here with
///    the license restore (a code emailed to the license email).
const shopSigninOfferKey = 'nexapos.shopSignin.primaryOffer';

/// What turning sign-in on is approved as (password + authenticator code).
const turnOnShopSigninAction = 'Turn on sign-in on new devices';

/// The waiting "make this the main device?" question on a device that signed in to its shop.
class ShopSigninOffer {
  const ShopSigninOffer({
    required this.token,
    required this.email,
    required this.expiresAt,
    this.primaryLabel = '',
    this.primaryLastSeen,
  });

  final String token;

  /// The email signed in with: filled in when the paid license is moved here.
  final String email;
  final DateTime expiresAt;

  /// The shop's main device when this device signed in (it leaves the shop if this one takes over).
  final String primaryLabel;
  final DateTime? primaryLastSeen;

  Map<String, dynamic> toJson() => {
    'token': token,
    'email': email,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'primaryLabel': primaryLabel,
    'primaryLastSeen': primaryLastSeen?.toUtc().toIso8601String(),
  };

  static ShopSigninOffer? fromJson(Object? decoded) {
    if (decoded is! Map) return null;
    final token = decoded['token'];
    final expires = DateTime.tryParse(decoded['expiresAt'] as String? ?? '');
    if (token is! String || token.isEmpty || expires == null) return null;
    return ShopSigninOffer(
      token: token,
      email: decoded['email'] as String? ?? '',
      expiresAt: expires,
      primaryLabel: decoded['primaryLabel'] as String? ?? '',
      primaryLastSeen: DateTime.tryParse(decoded['primaryLastSeen'] as String? ?? ''),
    );
  }
}

final shopSigninServiceProvider = Provider<ShopSigninService>((ref) => ShopSigninService(ref));

class ShopSigninService {
  ShopSigninService(this._ref);

  final Ref _ref;

  /// [given] when the caller already has this device's shop credentials (Sync & Invites); else the saved ones.
  Future<PaystackCredentials> _credentials([PaystackCredentials? given]) async {
    final credentials = given ?? await _ref.read(paystackCredentialsServiceProvider).load();
    if (!credentials.isConfigured) {
      throw StateError('Connect this device to its shop first.');
    }
    return credentials;
  }

  /// Whether signing in on new devices is on for this shop (the main device asks).
  Future<ShopSigninStatus> status({PaystackCredentials? credentials}) async {
    credentials = await _credentials(credentials);
    return _ref
        .read(platformOnboardingGatewayProvider)
        .shopSigninStatus(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey);
  }

  /// Turns it on with [email] and the authenticator key of the administrator who gave [approval] (which must have
  /// asked for the authenticator code). A current code from that key goes along, which the server checks.
  Future<ShopSigninStatus> turnOn({
    required String email,
    required ActionApproval approval,
    PaystackCredentials? credentials,
  }) async {
    final sensitive = _ref.read(sensitiveActionProvider);
    final secret = await sensitive.authenticatorSecretFor(approval);
    if (secret == null) {
      throw StateError('Set up the authenticator on this device first, then try again.');
    }
    await sensitive.consume(approval, turnOnShopSigninAction);
    credentials = await _credentials(credentials);
    return _ref
        .read(platformOnboardingGatewayProvider)
        .turnOnShopSignin(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          email: email.trim(),
          secret: secret,
          code: sensitive.currentCode(secret),
        );
  }

  Future<void> turnOff({PaystackCredentials? credentials}) async {
    credentials = await _credentials(credentials);
    await _ref
        .read(platformOnboardingGatewayProvider)
        .turnOffShopSignin(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey);
  }

  /// Keeps the grant a sign-in gave (nothing to keep for a web device, which gets none).
  Future<void> saveOffer(ShopSigninJoin join, String email) async {
    final token = join.primaryToken;
    if (token == null) return;
    final offer = ShopSigninOffer(
      token: token,
      email: email.trim(),
      // A few minutes short of the server's own end, so the question is not asked once it can no longer work.
      expiresAt: _ref.read(clockProvider).now().add(Duration(hours: join.grantHours) - const Duration(minutes: 5)),
      primaryLabel: join.primaryLabel,
      primaryLastSeen: join.primaryLastSeen,
    );
    await _ref.read(secureStorageProvider).write(key: shopSigninOfferKey, value: jsonEncode(offer.toJson()));
  }

  /// The waiting question, or null (none, or its time is up - then it is dropped).
  Future<ShopSigninOffer?> pendingOffer() async {
    final storage = _ref.read(secureStorageProvider);
    final raw = await storage.read(key: shopSigninOfferKey);
    if (raw == null || raw.isEmpty) return null;
    ShopSigninOffer? offer;
    try {
      offer = ShopSigninOffer.fromJson(jsonDecode(raw));
    } catch (_) {}
    if (offer == null || !_ref.read(clockProvider).now().isBefore(offer.expiresAt)) {
      await storage.delete(key: shopSigninOfferKey);
      return null;
    }
    return offer;
  }

  Future<void> dropOffer() => _ref.read(secureStorageProvider).delete(key: shopSigninOfferKey);

  /// Makes this device the shop's main device with [offer]'s grant; the former main device leaves the shop. Returns
  /// the names of the devices that left. A grant the server no longer takes is dropped (asking again cannot help).
  Future<List<String>> takePrimary(ShopSigninOffer offer) async {
    final credentials = await _credentials();
    try {
      final removed = await _ref
          .read(platformOnboardingGatewayProvider)
          .takePrimaryWithSignin(
            baseUrl: credentials.baseUrl,
            apiKey: credentials.apiKey,
            token: offer.token,
          );
      await dropOffer();
      return removed;
    } on PaystackException catch (e) {
      if (e.statusCode == 422 || e.statusCode == 409) await dropOffer();
      rethrow;
    }
  }
}

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/secure_storage_provider.dart';
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../entities/paystack_credentials.dart';
import '../entities/user_role.dart';
import 'paystack_credentials_service.dart';
import 'sensitive_action_service.dart';
import 'session_service.dart';

/// Sign in on a new device with the shop's email (2.1.28). Owner, 2026-12-30: "instead of having to go to the main
/// device and changing the transfer ... a login using email and authenticator code (on a new device) will transfer the
/// data and you'll be asked if you want to change the primary device to that current one". ON BY DEFAULT since 2.1.30
/// (owner, 2027-01-02), with a code emailed to the shop's email plus the administrator's authenticator code when the
/// shop has one.
///
///  - THE SHOP'S EMAIL: a shop that paid starts with the email its license was bought with (the shop's server takes
///    it when the main device asks). The others see a card on the main device's dashboard: an administrator enters an
///    email with their password and confirms it with a code sent there. An administrator who has an authenticator on
///    this device adds it at the same time, so signing in needs its code too.
///  - A NEW device signs in on the join screen: the email, then the code emailed to it (and the authenticator code if
///    the shop has one). It joins the shop like an invite code does and its data downloads. An installed app also gets
///    a one-time grant (24 hours) to become the main device, kept here as the [ShopSigninOffer] until it is used or
///    turned down.
///  - Once the data is here, the sign-in screen asks "Make this the main device?": yes makes it the main device, the
///    former main device leaves the shop (it goes back to the payments page), and the paid license is moved here with
///    the license restore (a code emailed to the license email).
const shopSigninOfferKey = 'nexapos.shopSignin.primaryOffer';

/// What adding the administrator's authenticator to sign-in is approved as (password + authenticator code).
const turnOnShopSigninAction = 'Turn on sign-in on new devices';

/// Where "Later" on the dashboard's "set the shop's email" card is kept (when it was pressed).
const shopSigninEmailLaterKey = 'nexapos.shopSignin.emailLater';

/// How long "Later" hides the dashboard card.
const shopSigninEmailLaterFor = Duration(hours: 24);

/// An email address the shop's server takes.
bool shopSigninEmailOk(String email) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email.trim()) && email.trim().length <= 190;

/// A confirmation on its way: the email a code was sent to, and the administrator's authenticator key to add with it
/// (held only until the code is typed in, never stored).
class ShopSigninPendingEmail {
  const ShopSigninPendingEmail({required this.email, required this.password, this.secret, this.minutes = 15});
  final String email;
  final String password;
  final String? secret;
  final int minutes;
}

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

  /// Whether the signed-in administrator has an authenticator on this device (then it is added with the email).
  Future<bool> hasAuthenticator() async {
    final user = _ref.read(sessionProvider);
    if (user == null) return false;
    return _ref.read(sensitiveActionProvider).isEnrolled(user.id);
  }

  /// Step 1 of setting the shop's email: [password] (and, when the administrator has an authenticator here,
  /// [authenticatorCode]) is checked on this device, then the shop's server checks the password again and emails a
  /// code to [email].
  Future<ShopSigninPendingEmail> startEmail({
    required String email,
    required String password,
    String? authenticatorCode,
    PaystackCredentials? credentials,
  }) async {
    final user = _ref.read(sessionProvider);
    if (user == null || user.role != UserRole.admin) {
      throw StateError('Sign in as an administrator first.');
    }
    email = email.trim().toLowerCase();
    if (!shopSigninEmailOk(email)) throw StateError('Enter a valid email address.');
    if (password.isEmpty) throw StateError('Enter your password.');
    final sensitive = _ref.read(sensitiveActionProvider);
    String? secret;
    if (await sensitive.isEnrolled(user.id)) {
      final approval = await sensitive.approve(
        username: user.username,
        password: password,
        code: (authenticatorCode ?? '').replaceAll(RegExp(r'\s'), ''),
        action: turnOnShopSigninAction,
      );
      secret = await sensitive.authenticatorSecretFor(approval);
      await sensitive.consume(approval, turnOnShopSigninAction);
    } else {
      await sensitive.verifyPassword(user.username, password);
    }
    credentials = await _credentials(credentials);
    final minutes = await _ref
        .read(platformOnboardingGatewayProvider)
        .startShopSigninEmail(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          email: email,
          userId: user.id,
          password: password,
        );
    return ShopSigninPendingEmail(email: email, password: password, secret: secret, minutes: minutes);
  }

  /// Sends the code again (the administrator's password was checked for the first one).
  Future<ShopSigninPendingEmail> resendEmail(ShopSigninPendingEmail pending, {PaystackCredentials? credentials}) async {
    final user = _ref.read(sessionProvider);
    if (user == null) throw StateError('Sign in as an administrator first.');
    credentials = await _credentials(credentials);
    final minutes = await _ref
        .read(platformOnboardingGatewayProvider)
        .startShopSigninEmail(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          email: pending.email,
          userId: user.id,
          password: pending.password,
        );
    return ShopSigninPendingEmail(email: pending.email, password: pending.password, secret: pending.secret, minutes: minutes);
  }

  /// Step 2: the emailed [code] sets the email and turns sign-in on (with the administrator's authenticator, if any).
  Future<ShopSigninStatus> confirmEmail(
    ShopSigninPendingEmail pending,
    String code, {
    PaystackCredentials? credentials,
  }) async {
    code = code.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(code)) throw StateError('Enter the 6-digit code from the email.');
    credentials = await _credentials(credentials);
    final secret = pending.secret;
    final status = await _ref
        .read(platformOnboardingGatewayProvider)
        .confirmShopSigninEmail(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          email: pending.email,
          code: code,
          secret: secret,
          secretCode: secret == null ? null : _ref.read(sensitiveActionProvider).currentCode(secret),
        );
    await _ref.read(secureStorageProvider).delete(key: shopSigninEmailLaterKey);
    return status;
  }

  /// Adds the authenticator of the administrator who gave [approval] (it must have asked for the authenticator code);
  /// the shop's server checks [password] too.
  Future<ShopSigninStatus> addAuthenticator({
    required ActionApproval approval,
    required String password,
    PaystackCredentials? credentials,
  }) async {
    final user = _ref.read(sessionProvider);
    if (user == null) throw StateError('Sign in as an administrator first.');
    final sensitive = _ref.read(sensitiveActionProvider);
    final secret = await sensitive.authenticatorSecretFor(approval);
    if (secret == null) {
      throw StateError('Set up the authenticator on this device first, then try again.');
    }
    await sensitive.consume(approval, turnOnShopSigninAction);
    credentials = await _credentials(credentials);
    return _ref
        .read(platformOnboardingGatewayProvider)
        .setShopSigninAuthenticator(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          userId: user.id,
          password: password,
          secret: secret,
          code: sensitive.currentCode(secret),
        );
  }

  /// Signing in no longer needs the authenticator code ([password] is the administrator's, checked here and by the
  /// shop's server).
  Future<ShopSigninStatus> removeAuthenticator({required String password, PaystackCredentials? credentials}) async {
    final user = _ref.read(sessionProvider);
    if (user == null) throw StateError('Sign in as an administrator first.');
    await _ref.read(sensitiveActionProvider).verifyPassword(user.username, password);
    credentials = await _credentials(credentials);
    return _ref
        .read(platformOnboardingGatewayProvider)
        .setShopSigninAuthenticator(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
          userId: user.id,
          password: password,
        );
  }

  /// Off keeps the email (it is never switched on again by itself); on needs an email set.
  Future<ShopSigninStatus> turn({required bool on, PaystackCredentials? credentials}) async {
    credentials = await _credentials(credentials);
    return _ref
        .read(platformOnboardingGatewayProvider)
        .switchShopSignin(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey, on: on);
  }

  /// Whether the dashboard's "set the shop's email" card was put off (for [shopSigninEmailLaterFor]).
  Future<bool> emailCardPutOff() async {
    final raw = await _ref.read(secureStorageProvider).read(key: shopSigninEmailLaterKey);
    final at = DateTime.tryParse(raw ?? '');
    return at != null && _ref.read(clockProvider).now().isBefore(at.add(shopSigninEmailLaterFor));
  }

  Future<void> putOffEmailCard() => _ref
      .read(secureStorageProvider)
      .write(key: shopSigninEmailLaterKey, value: _ref.read(clockProvider).now().toUtc().toIso8601String());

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

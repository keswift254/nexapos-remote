import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:otp/otp.dart';

import '../../core/providers.dart';
import '../../core/secure_storage_provider.dart';
import '../../core/utils/clock.dart';
import '../entities/user_role.dart';
import 'auth_service.dart';
import 'session_service.dart';

final sensitiveActionProvider = Provider<SensitiveActionService>(
  (ref) => SensitiveActionService(
    ref.watch(authServiceProvider),
    ref.watch(secureStorageProvider),
    ref.watch(clockProvider),
    () => ref.read(sessionProvider)?.id,
  ),
);

/// Length of a new authenticator key (base32 characters).
const authenticatorKeyLength = 16;

/// A key this app made: 16 characters since 2.1.6, 32 before.
bool isAuthenticatorKey(String key) => RegExp(r'^(?:[A-Z2-7]{16}|[A-Z2-7]{32})$').hasMatch(key);

/// The key in groups of four, easier to read and type ("ABCD EFGH ..."); authenticator apps ignore the spaces.
String groupedAuthenticatorKey(String key) => [
  for (var i = 0; i < key.length; i += 4) key.substring(i, i + 4 > key.length ? key.length : i + 4),
].join(' ');

class ActionApproval {
  final String userId;
  final String action;
  final DateTime expires;
  /// Which roles may have given this approval (an administrator only, unless the action says otherwise).
  final Set<UserRole> roles;
  bool _used = false;
  ActionApproval._(this.userId, this.action, this.expires, this.roles);
}

/// Who may confirm an action that only administrators may do (almost all of them).
const administratorsOnly = {UserRole.admin};

/// Device-local second factor, never exported or shared through shop sync.
class SensitiveActionService {
  final AuthService auth;
  final FlutterSecureStorage storage;
  final Clock clock;
  final String? Function() currentUserId;
  SensitiveActionService(
    this.auth,
    this.storage,
    this.clock,
    this.currentUserId,
  );

  String _key(String id) => 'nexapos.security.$id';

  Future<Map<String, dynamic>> _state(String id) async {
    final value = await storage.read(key: _key(id));
    return value == null
        ? {}
        : Map<String, dynamic>.from(jsonDecode(value) as Map);
  }

  Future<String> verifyPassword(
    String username,
    String password, {
    Set<UserRole> roles = administratorsOnly,
  }) async {
    final id = currentUserId();
    if (id == null) throw StateError('Sign in as an administrator first.');
    final state = await _state(id);
    if ((state['lockedUntil'] as int? ?? 0) >
        clock.now().millisecondsSinceEpoch) {
      throw StateError('Too many attempts. Try again in five minutes.');
    }
    final result = await auth.login(username, password);
    final user = result.when(ok: (user) => user, failure: (_) => null);
    if (user == null || user.id != id || !roles.contains(user.role)) {
      await _failure(id, state);
      throw StateError(
        roles == administratorsOnly
            ? 'Administrator credentials were not accepted.'
            : 'Your password was not accepted.',
      );
    }
    return id;
  }

  Future<bool> isEnrolled(String id) async =>
      (await _state(id))['secret'] != null;

  /// 16 base32 characters (80 bits): the shortest key authenticator apps take, and quicker to type than the 32 used
  /// before 2.1.6. Keys set up earlier stay valid (see [isAuthenticatorKey]).
  String newSecret() {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final random = Random.secure();
    return List.generate(authenticatorKeyLength, (_) => alphabet[random.nextInt(32)]).join();
  }

  int? _matchingStep(String secret, String code) {
    if (!RegExp(r'^\d{6}$').hasMatch(code)) return null;
    final step = clock.now().millisecondsSinceEpoch ~/ 30000;
    for (final candidate in [step, step - 1, step + 1]) {
      final expected = OTP.generateTOTPCodeString(
        secret,
        candidate * 30000,
        algorithm: Algorithm.SHA1,
        isGoogle: true,
      );
      if (OTP.constantTimeVerification(expected, code)) return candidate;
    }
    return null;
  }

  Future<void> _failure(String id, Map<String, dynamic> state) async {
    final attempts = (state['attempts'] as int? ?? 0) + 1;
    state['attempts'] = attempts;
    if (attempts >= 5) {
      state['attempts'] = 0;
      state['lockedUntil'] = clock
          .now()
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch;
    }
    await storage.write(key: _key(id), value: jsonEncode(state));
  }

  Future<ActionApproval> approve({
    required String username,
    required String password,
    required String code,
    required String action,
    String? enrollmentSecret,
  }) async {
    final id = await verifyPassword(username, password);
    final state = await _state(id);
    final savedSecret = state['secret'] as String?;
    final secret = savedSecret ?? enrollmentSecret;
    if (secret == null || !isAuthenticatorKey(secret)) {
      throw StateError('Set up an authenticator before continuing.');
    }
    final step = _matchingStep(secret, code.trim());
    if (step == null || step <= (state['lastStep'] as int? ?? -1)) {
      await _failure(id, state);
      throw StateError(
        'Invalid or already used code. Use the next authenticator code.',
      );
    }
    await storage.write(
      key: _key(id),
      value: jsonEncode({
        'secret': secret,
        'lastStep': step,
        'attempts': 0,
        'lockedUntil': 0,
      }),
    );
    return ActionApproval._(
      id,
      action,
      clock.now().add(const Duration(minutes: 5)),
      administratorsOnly,
    );
  }

  /// Same admin re-authentication as [approve], without the per-device
  /// authenticator step - for an action whose entire effect is local to
  /// THIS device (leaving a joined shop resets only the device doing the
  /// leaving; it touches no shared shop data, settlement, or other
  /// devices), unlike inviting a device or exporting a backup, where that
  /// extra step earns its friction. Being logged in as an admin to reach
  /// the screen this guards is already required and unaffected by this -
  /// this is the SECOND check, re-confirming the same admin right now.
  ///
  /// [roles] widens who may confirm for an action an administrator AND a manager may do (a refund):
  /// the person still re-types their own password, they just do not have to be an administrator.
  Future<ActionApproval> approveWithPasswordOnly({
    required String username,
    required String password,
    required String action,
    Set<UserRole> roles = administratorsOnly,
  }) async {
    final id = await verifyPassword(username, password, roles: roles);
    return ActionApproval._(
      id,
      action,
      clock.now().add(const Duration(minutes: 5)),
      roles,
    );
  }

  /// The authenticator key of the administrator who just gave [approval] (an approval that required the
  /// authenticator code, still fresh and unused), or null. 2.1.28: the shop's main device sends it to the shop's
  /// server (kept encrypted there) when the owner turns on signing in on a new device, so the owner signs in there
  /// with the authenticator entry they already use. Never stored or shown anywhere else.
  Future<String?> authenticatorSecretFor(ActionApproval approval) async {
    if (approval._used || !clock.now().isBefore(approval.expires)) return null;
    final secret = (await _state(approval.userId))['secret'] as String?;
    return secret != null && isAuthenticatorKey(secret) ? secret : null;
  }

  /// The current 6-digit code for [secret] (by this device's clock).
  String currentCode(String secret) => OTP.generateTOTPCodeString(
    secret,
    clock.now().millisecondsSinceEpoch,
    algorithm: Algorithm.SHA1,
    isGoogle: true,
  );

  Future<void> consume(ActionApproval approval, String action) async {
    if (approval._used ||
        approval.action != action ||
        currentUserId() != approval.userId ||
        !clock.now().isBefore(approval.expires)) {
      throw StateError('Authorization expired. Verify your identity again.');
    }
    approval._used = true;
    final users = await auth.getAllUsers();
    if (!users.any(
      (u) =>
          u.id == approval.userId &&
          u.isActive &&
          approval.roles.contains(u.role),
    )) {
      throw StateError(
        approval.roles == administratorsOnly
            ? 'Administrator access is required.'
            : 'You are not allowed to do this.',
      );
    }
  }
}

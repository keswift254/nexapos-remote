import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/providers.dart';
import '../../core/secure_storage_provider.dart';
import '../../core/result.dart';
import '../../core/utils/monotonic_clock.dart';
import '../../data/licensing/license_gateway.dart';
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import 'license_lease.dart';
import 'paystack_credentials_service.dart';
import 'session_service.dart';
import 'shop_signin_service.dart';
import 'sync_service.dart';
import 'trial_device_fingerprint.dart';

export 'license_lease.dart' show LeaseOffer, LicenseLease;

part 'license_service.g.dart';

const _leaseKey = 'nexapos.license.lease';
const _tokenKey = 'nexapos.license.activationToken';
const _validUntilKey = 'nexapos.license.validUntil';
const _ownCountKey = 'nexapos.license.ownCount';
const _lastEndKey = 'nexapos.license.lastEnd';
const _membershipKey = 'nexapos.license.shopMembership';

/// '1' while the license this device holds is a free trial (owner, 2026-12-04):
/// written before the trial's token and removed with it, or when a bought
/// license replaces it; put right from the license server's word on every check.
const _trialKey = 'nexapos.license.trial';

/// '1' once this device has started its free trial - it is offered once.
const _trialUsedKey = 'nexapos.license.trialUsed';

/// The stamp of the ended license this device last told the platform about, so an
/// ending is reported once (and retried until it gets through).
const _endReportedKey = 'nexapos.license.endReported';

/// How long a device that reports its license to the platform waits before
/// repeating the same report - or before asking again after being refused.
const _reportAgain = Duration(minutes: 30);

/// Whether a cached, still-valid activation exists on this device - the
/// single source of truth app.dart's redirect guard checks, mirroring
/// how hasAnyUsersProvider backs the setup-wizard gate: a plain
/// autodispose FutureProvider re-read fresh on every redirect call
/// rather than cached reactive state, so there's no restore-timing race
/// to get wrong on cold start. Delegates to LicenseService so the same
/// "is the cached license still within its valid_until window" check
/// backs both this and the periodic offline re-check in
/// LicenseService.backgroundVerify.
@riverpod
Future<bool> hasCachedLicense(Ref ref) {
  return ref.watch(licenseServiceProvider).hasAppAccess();
}

/// Purely a ping for _RouterRefreshNotifier to listen to - the int
/// itself carries no meaning beyond "something changed, re-run
/// redirect", which then re-reads hasCachedLicenseProvider fresh. Same
/// two-provider split sessionProvider/hasAnyUsersProvider use together
/// for the setup/login gate.
@Riverpod(keepAlive: true)
class LicenseChangeSignal extends _$LicenseChangeSignal {
  @override
  int build() => 0;

  void bump() => state++;
}

@Riverpod(keepAlive: true)
LicenseGateway licenseGateway(Ref ref) => LicenseGateway();

@Riverpod(keepAlive: true)
LicenseService licenseService(Ref ref) {
  return LicenseService(ref);
}

enum LicenseState {
  /// Licensed and within its validity window (or it never expires).
  active,

  /// The validity window has ended.
  expired,

  /// The vendor ended it before its time (a refund, a dispute).
  revoked,

  /// No license of its own: joined a shop owned by another device, whose
  /// access is kept alive by re-confirming the membership online.
  joined,
  notActivated,
}

/// What the Settings > License screen shows. Read-only: building one never
/// changes what the device has stored (clearing an ended license, and the
/// lock back to the activation screen that follows, stay [backgroundVerify]'s job).
class LicenseStatus {
  const LicenseStatus({
    required this.state,
    this.validUntil,
    this.joinedVerifiedAt,
    this.checkedWithServer = false,
    this.sharedRemaining,
    this.sharedNeverExpires = false,
    this.remaining,
    this.trial = false,
  });

  final LicenseState state;

  /// The license this device holds is its free trial.
  final bool trial;

  /// Time left on the license this device itself holds, as counted here (or as
  /// the server just computed it). Null when it never expires or is not known.
  final Duration? remaining;

  /// Joined devices only: time left on the shop's license, as received from
  /// the shop's main device and counted down here. Null until one was received.
  final Duration? sharedRemaining;
  final bool sharedNeverExpires;

  /// End of the license window. Null while [state] is [LicenseState.active]
  /// means it never expires.
  final DateTime? validUntil;

  /// Joined devices only: when this device last confirmed its membership.
  final DateTime? joinedVerifiedAt;

  /// True when the license server answered just now; false when this is only
  /// what the device has saved (offline, or the server did not answer).
  final bool checkedWithServer;
}

enum LicenseEndReason {
  /// The validity window ran out.
  expired,

  /// The vendor ended it before its time.
  revoked,

  /// A joined device: the license of the shop it follows ran out.
  shopLicenseExpired,

  /// The free trial's hours are over.
  trialEnded,

  /// The shop's server says this device is no longer in its shop: the main device removed it (Connected Devices),
  /// or another device became the main device by signing in (2.1.28). Its shop data was cleared from here.
  removedFromShop,
}

/// Why the license this device used to hold no longer counts - what the
/// activation screen tells the user instead of a bare "Activate NexaPOS".
/// Written the moment [LicenseService.backgroundVerify] locks the app, and
/// removed once a license is activated again.
class LicenseEnd {
  const LicenseEnd({
    required this.reason,
    this.validUntil,
    this.noticedAt,
    this.stamp,
  });

  final LicenseEndReason reason;

  /// When the ending was established, ms since 1970 - by the license server's
  /// clock when it said so. Puts it in order against other statements about the
  /// shop's license (see [LicenseLease.stamp]).
  final int? stamp;

  /// The license's end date, when it had one.
  final DateTime? validUntil;

  /// When this device found out.
  final DateTime? noticedAt;

  Map<String, dynamic> toJson() => {
    'reason': reason.name,
    'validUntil': validUntil?.toUtc().toIso8601String(),
    'noticedAt': noticedAt?.toUtc().toIso8601String(),
    if (stamp != null) 'stamp': stamp,
  };

  static LicenseEnd? fromJson(Object? decoded) {
    if (decoded is! Map) return null;
    final reason = LicenseEndReason.values
        .where((r) => r.name == decoded['reason'])
        .firstOrNull;
    if (reason == null) return null;
    return LicenseEnd(
      reason: reason,
      validUntil: DateTime.tryParse(decoded['validUntil'] as String? ?? ''),
      noticedAt: DateTime.tryParse(decoded['noticedAt'] as String? ?? ''),
      stamp: decoded['stamp'] is num ? (decoded['stamp'] as num).toInt() : null,
    );
  }
}

/// What [LicenseService.acceptLease] does with a statement about the shop's license.
enum _Adoption {
  /// Ignore it.
  none,

  /// The same news as held, only newer: keep this device's own count, remember
  /// the newer stamp.
  restamp,

  /// Replace what is held with it.
  replace,
}

/// How long a joined device may go without confirming its membership online
/// before it locks - the same 24 hours [LicenseService.hasAppAccess] enforces.
const joinedMembershipGrace = Duration(hours: 24);

/// Online-activate-once, offline-run-forever: [activate] is the only
/// call that must succeed while online; after that the cached token
/// (plus an optional cached valid_until) alone gates the app, and
/// [backgroundVerify] just silently re-checks whenever internet happens
/// to be available. See nexapos-license-server memory doc for the full
/// design rationale.
class LicenseService {
  final Ref _ref;

  LicenseService(this._ref)
    : _leaseCountdown = LeaseCountdown(
        _ref.read(clockProvider),
        _ref.read(monotonicClockProvider),
      );

  final LeaseCountdown _leaseCountdown;
  Duration? _lastLeaseWrite;

  /// Counts the license THIS device holds (as opposed to [_leaseCountdown],
  /// which counts a joined device's borrowed one) - see [_advanceOwn].
  late final LeaseCountdown _ownCountdown = LeaseCountdown(
    _ref.read(clockProvider),
    _ref.read(monotonicClockProvider),
  );
  Duration? _lastOwnWrite;

  // While a deliberate change of the device clock is under way (see
  // [withClockCorrection]) both counts stand still, at what they were when it
  // began.
  bool _clockCorrection = false;
  LicenseLease? _frozenOwn;
  LicenseLease? _frozenLease;

  /// Runs [correction] - a deliberate, verified change of the device's date
  /// and time (see WindowsTimeFixService) - without that change being mistaken
  /// for time passing. The countdowns cannot tell "the date was corrected" from
  /// "the date was tampered with", and a correction that moves the clock forward
  /// would otherwise be charged to the license as if that time had gone by.
  /// So they stand still while [correction] runs and are re-anchored to the new
  /// clock afterwards, charged only for the time [correction] really took, as
  /// the monotonic clock (which a date change cannot touch) measured it.
  Future<T> withClockCorrection<T>(Future<T> Function() correction) async {
    if (_clockCorrection) return correction();
    _frozenOwn = await _advanceOwn();
    _frozenLease = await _advanceLease();
    final monotonic = _ref.read(monotonicClockProvider);
    final startedAt = monotonic.elapsed();
    _clockCorrection = true;
    try {
      return await correction();
    } finally {
      _clockCorrection = false;
      final took = monotonic.elapsed() - startedAt;
      final wall = _ref.read(clockProvider).now();
      LicenseLease reanchored(LicenseLease held) =>
          held.neverExpires || held.isExpired
          ? held.copyWith(accountedAt: wall)
          : held.copyWith(
              remaining: _atLeastZero(held.remaining - took),
              accountedAt: wall,
            );
      final own = _frozenOwn;
      if (own != null) {
        final next = reanchored(own);
        await _writeOwn(next);
        _ownCountdown
          ..reset()
          ..advance(next);
      }
      final lease = _frozenLease;
      if (lease != null) {
        final next = reanchored(lease);
        await _writeLease(next);
        _leaseCountdown
          ..reset()
          ..advance(next);
      }
      _frozenOwn = null;
      _frozenLease = null;
    }
  }

  /// A received lease replaces the one already held only when it has more
  /// time left by at least this much - shared counts differ by seconds, and
  /// that must not cause a rewrite on every exchange.
  static const _leaseAdoptMargin = Duration(minutes: 1);

  Future<Map<String, dynamic>?> _membership() async {
    final raw = await _ref
        .read(secureStorageProvider)
        .read(key: _membershipKey);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {'blocked': true};
    }
  }

  Future<bool> get membershipBlocked async =>
      (await _membership())?['blocked'] == true;

  /// True for a device that got into its current shop by joining it (an
  /// invite code, or DeviceReconnectService's no-code reconnect - see
  /// confirmJoinedMembership), as opposed to the device that founded the
  /// shop by activating a license key. Purely local, no network call - lets
  /// a screen tell the two apart (e.g. "Leave this shop") without first
  /// asking the server who owns what.
  Future<bool> get isJoinedMember async => await _membership() != null;

  Future<bool> hasAppAccess() async {
    final membership = await _membership();
    if (membership?['blocked'] == true) return false;
    if (await hasValidCachedLicense()) return true;
    if (membership == null) return false;
    // A joined device that has been given the shop's license lives by it: it
    // works, online or not, until that license runs out. It is only a device
    // that never received one (its shop's main device is on an older version,
    // or they have never been in touch) that still has to re-confirm online.
    final lease = await _advanceLease();
    if (lease != null) {
      if (lease.isExpired) return false;
      return membership['deviceId'] ==
          await _ref.read(syncMetadataProvider).deviceId();
    }
    final verified = DateTime.tryParse(
      membership['verifiedAt'] as String? ?? '',
    );
    if (verified == null) return false;
    final now = _ref.read(clockProvider).now();
    if (now.isBefore(verified.subtract(leaseClockTolerance)) ||
        now.difference(verified) >= joinedMembershipGrace) {
      return false;
    }
    return membership['deviceId'] ==
        await _ref.read(syncMetadataProvider).deviceId();
  }

  /// True for a device that joined a shop and is locked out right now only
  /// because it has not been able to confirm that membership online (more than
  /// [joinedMembershipGrace] ago, or its clock reads earlier than the last
  /// confirmation). Nothing was removed: its data is intact and it reopens by
  /// itself the next time a check gets through, so the activation screen tells
  /// it to get online instead of looking like a fresh install. Deliberately
  /// derived from [hasAppAccess], the very rule that locked it, so this notice
  /// can never disagree with the lock. A confirmed removal is a different
  /// thing (the membership is gone, [membershipBlocked]) and gets no notice.
  Future<bool> joinedShopNeedsInternet() async {
    final membership = await _membership();
    if (membership == null || membership['blocked'] == true) return false;
    // Following the shop's license, the only way to be locked is for that
    // license to have run out - a different message, and no internet needed.
    if (await _readLease() != null) return false;
    return !await hasAppAccess();
  }

  Future<LicenseLease?> _readLease() async {
    final raw = await _ref.read(secureStorageProvider).read(key: _leaseKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return LicenseLease.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeLease(LicenseLease lease) async {
    _lastLeaseWrite = _ref.read(monotonicClockProvider).elapsed();
    await _ref
        .read(secureStorageProvider)
        .write(key: _leaseKey, value: jsonEncode(lease.toJson()));
  }

  /// The lease this joined device follows, brought up to date with the present
  /// (see [LeaseCountdown] for exactly how time is counted). Saved at most every
  /// few seconds - the count is rebuilt from what is saved, so a crash costs
  /// nothing but the last few seconds' rounding.
  Future<LicenseLease?> _advanceLease() async {
    if (_clockCorrection) return _frozenLease;
    final saved = await _readLease();
    if (saved == null) return null;
    final advanced = _leaseCountdown.advance(saved);
    final last = _lastLeaseWrite;
    final now = _ref.read(monotonicClockProvider).elapsed();
    if (last == null ||
        now - last >= const Duration(seconds: 5) ||
        (advanced.isExpired && !saved.isExpired)) {
      await _writeLease(advanced);
    }
    return advanced;
  }

  /// The shop's license as this device currently counts it, or null when this
  /// device does not follow one. For the Settings screen.
  Future<LicenseLease?> currentLease() => _advanceLease();

  /// What to hand to another device of the same shop. The shop's main device
  /// (the one holding the license) offers the time its own license has left;
  /// a joined device passes on the lease it follows. Null when there is
  /// nothing worth giving (no license at all).
  ///
  /// An ENDED license is offered too - as zero time left, carrying the stamp
  /// that says how recent that news is - so a device holding time from before is
  /// told it is over (it used to be simply not offered, and the device counted on).
  /// Without a stamp there is nothing to put it in order with, and it stays not
  /// offered, as before.
  Future<LeaseOffer?> leaseToShare() async {
    final own = await _advanceOwn();
    // A free trial is for this one device: it is never the shop's license to share.
    if (own != null) return await isOnTrial() ? null : _offerOf(own);
    final ended = await _endedOffer();
    if (ended != null) return ended;
    final lease = await _advanceLease();
    return lease == null ? null : _offerOf(lease);
  }

  /// True for a device whose OWN license ended (it expired or was revoked) and was
  /// cleared: it keeps to the shop's network anyway, so the shop's joined devices
  /// - which ask it for the license's state - hear that it is over.
  Future<bool> get announcesEndedLicense async => await _endedOffer() != null;

  LeaseOffer? _offerOf(LicenseLease lease) {
    if (lease.isExpired && lease.stamp == null) return null;
    return LeaseOffer(
      remaining: lease.isExpired ? Duration.zero : lease.remaining,
      neverExpires: lease.neverExpires,
      stamp: lease.stamp,
    );
  }

  /// This device held the shop's license, it ended (expired or was revoked) and
  /// was cleared: what it tells the shop's other devices.
  Future<LeaseOffer?> _endedOffer() async {
    final end = await _readLastEnd(_ref.read(secureStorageProvider));
    if (end == null || end.stamp == null) return null;
    if (end.reason != LicenseEndReason.expired &&
        end.reason != LicenseEndReason.revoked) {
      return null;
    }
    return LeaseOffer(remaining: Duration.zero, stamp: end.stamp);
  }

  /// Takes the shop's license as another device of the shop, or the platform,
  /// says it stands. Only a joined device follows a lease, and one holding a valid
  /// license of its own never does.
  ///
  /// The shop's MAIN device is the reference, and what it says last wins, whether
  /// that gives the shop more time or less: every statement carries a stamp (when
  /// the license server last vouched for it), and one with a later stamp replaces
  /// what is held - so an expiry or a revoke reaches a device that was still
  /// counting down, and a renewal reaches one that had run out. A statement with an
  /// EARLIER stamp (a stale relay from a device that has not caught up) is ignored.
  /// One with the SAME stamp is the same statement counted by another device: it
  /// only replaces what is held when it has more time, or - from the platform
  /// ([fromPlatform], whose figure is exact) - when the two counts differ.
  /// A statement from a version that does not stamp can only extend a lease that
  /// is not stamped either, as it always could. Returns whether it changed
  /// anything that matters.
  Future<bool> acceptLease(
    LeaseOffer offer, {
    bool fromPlatform = false,
  }) async {
    final membership = await _membership();
    if (membership == null || membership['blocked'] == true) return false;
    if (await hasValidCachedLicense()) return false;
    final current = await _advanceLease();
    final adoption = _adoption(current, offer, fromPlatform: fromPlatform);
    if (adoption == _Adoption.none) return false;
    final storage = _ref.read(secureStorageProvider);
    if (adoption == _Adoption.restamp) {
      // The same news, only newer: keep this device's own count, remember the stamp.
      await _writeLease(
        LicenseLease(
          remaining: current!.remaining,
          neverExpires: current.neverExpires,
          accountedAt: current.accountedAt,
          stamp: offer.stamp,
        ),
      );
      return false;
    }
    final adopted = LicenseLease(
      remaining: offer.remaining,
      neverExpires: offer.neverExpires,
      accountedAt: _ref.read(clockProvider).now(),
      stamp: offer.stamp,
    );
    await _writeLease(adopted);
    // Start counting from this very moment (rather than from the next check),
    // so a date change in the seconds after receiving it is not mistaken for
    // time the app was closed.
    _leaseCountdown
      ..reset()
      ..advance(adopted);
    // A renewal ends the "the shop's license expired" notice - an ending, of
    // course, does not.
    if (!adopted.isExpired) await storage.delete(key: _lastEndKey);
    _notifyAccessChanged();
    return true;
  }

  _Adoption _adoption(
    LicenseLease? current,
    LeaseOffer offer, {
    required bool fromPlatform,
  }) {
    if (current == null) return _Adoption.replace;
    final held = current.stamp;
    final stamp = offer.stamp;
    if (stamp == null) {
      // Unstamped (an older version): it can only extend, and never overrides a
      // stamped statement.
      if (held != null) return _Adoption.none;
      return _extends(current, offer) ? _Adoption.replace : _Adoption.none;
    }
    if (held != null && stamp < held) return _Adoption.none;
    if (held == null || stamp > held) {
      return _differs(current, offer) ? _Adoption.replace : _Adoption.restamp;
    }
    if (fromPlatform) {
      return _differs(current, offer) ? _Adoption.replace : _Adoption.none;
    }
    return _extends(current, offer) ? _Adoption.replace : _Adoption.none;
  }

  /// More time than held (by more than counting noise).
  bool _extends(LicenseLease current, LeaseOffer offer) => current.neverExpires
      ? false
      : offer.neverExpires ||
            offer.remaining > current.remaining + _leaseAdoptMargin;

  /// Different enough from what is held to be worth replacing it: a change of
  /// kind (ended / never ends), or a different time left by more than counting
  /// noise. Seconds of difference between two devices' counts are not.
  bool _differs(LicenseLease current, LeaseOffer offer) {
    if (current.neverExpires != offer.neverExpires) return true;
    if (offer.neverExpires) return false;
    if (current.isExpired != (offer.remaining <= Duration.zero)) return true;
    return (current.remaining - offer.remaining).abs() >= _leaseAdoptMargin;
  }

  /// A joined device, told by the platform what the shop's main device reported
  /// about the shop's license: it follows it, in either direction. Nothing is done
  /// when the main device has never reported (an older version, or not yet).
  Future<void> _followShopLicense(ClientStatus status) async {
    final license = status.license;
    if (license == null) return;
    Duration remaining;
    var neverExpires = false;
    switch (license.state) {
      case 'active':
        final end = license.validUntil;
        if (end == null) {
          neverExpires = license.neverExpires;
          if (!neverExpires) return;
          remaining = Duration.zero;
        } else {
          // Counted against the platform's clock, not this device's.
          final now = status.serverTime;
          if (now == null) return;
          remaining = _atLeastZero(end.difference(now));
        }
      case 'expired' || 'revoked':
        remaining = Duration.zero;
      default:
        return;
    }
    await acceptLease(
      LeaseOffer(
        remaining: remaining,
        neverExpires: neverExpires,
        stamp: license.checkedAt,
      ),
      fromPlatform: true,
    );
  }

  Duration? _lastReportAt;
  String? _lastReportSignature;
  Duration? _reportBackoffUntil;

  /// The shop's main device tells the platform what its license is - what the
  /// license server just said - so every device that joined the shop can follow
  /// it, not only those on the same network as this one. Best effort and quiet:
  /// nothing here may slow down or break a license check. The same report is not
  /// repeated for [_reportAgain]; a device the platform refuses (it is not the
  /// shop's main device) is not asked again for that long either. Returns whether
  /// the platform took it.
  Future<bool> _reportShopLicense({
    required String state,
    DateTime? validUntil,
    required int stamp,
  }) async {
    final monotonic = _ref.read(monotonicClockProvider).elapsed();
    final backoff = _reportBackoffUntil;
    if (backoff != null && monotonic < backoff) return false;
    final signature = '$state|${validUntil?.toUtc().toIso8601String()}';
    final last = _lastReportAt;
    if (signature == _lastReportSignature &&
        last != null &&
        monotonic - last < _reportAgain) {
      return true;
    }
    try {
      final credentials = await _ref
          .read(paystackCredentialsServiceProvider)
          .load();
      if (!credentials.isConfigured) return false;
      await _ref
          .read(platformOnboardingGatewayProvider)
          .reportShopLicense(
            baseUrl: credentials.baseUrl,
            apiKey: credentials.apiKey,
            state: state,
            validUntil: validUntil,
            checkedAt: stamp,
          );
      _lastReportSignature = signature;
      _lastReportAt = monotonic;
      return true;
    } on PaystackOfflineException {
      return false; // try again on the next check
    } on PaystackException {
      _reportBackoffUntil = monotonic + _reportAgain;
      return false;
    } catch (_) {
      return false;
    }
  }

  /// A license this device held has ended and been cleared: tell the platform (and
  /// through it the shop's joined devices) once, and keep trying until it goes
  /// through. Reports only a stamped ending, and only what THIS device held
  /// (a joined device's "the shop's license expired" note is not its to report).
  Future<void> _reportEndedLicense() async {
    final storage = _ref.read(secureStorageProvider);
    final end = await _readLastEnd(storage);
    final stamp = end?.stamp;
    if (end == null || stamp == null) return;
    final state = switch (end.reason) {
      LicenseEndReason.expired => 'expired',
      LicenseEndReason.revoked => 'revoked',
      LicenseEndReason.shopLicenseExpired => null,
      // Never reported: a free trial was never the shop's license.
      LicenseEndReason.trialEnded => null,
      // Not the license ending: this device left the shop.
      LicenseEndReason.removedFromShop => null,
    };
    if (state == null) return;
    if (await storage.read(key: _endReportedKey) == '$stamp') return;
    final taken = await _reportShopLicense(
      state: state,
      validUntil: end.validUntil,
      stamp: stamp,
    );
    if (taken) await storage.write(key: _endReportedKey, value: '$stamp');
  }

  /// Once the shop's license has run out on a device that follows it, say so
  /// once (the notice on the activation screen) and let the app re-check what
  /// this device may open. Runs on the app's regular background check.
  Future<void> _enforceLease() async {
    final lease = await _advanceLease();
    if (lease == null || !lease.isExpired) return;
    final storage = _ref.read(secureStorageProvider);
    final recorded = await storage.read(key: _lastEndKey);
    if (recorded != null &&
        recorded.contains(LicenseEndReason.shopLicenseExpired.name)) {
      return;
    }
    await storage.write(
      key: _lastEndKey,
      value: jsonEncode(
        LicenseEnd(
          reason: LicenseEndReason.shopLicenseExpired,
          noticedAt: _ref.read(clockProvider).now(),
        ).toJson(),
      ),
    );
    _notifyAccessChanged();
  }

  /// Called only after a successful invite redemption, never registration alone.
  Future<void> confirmJoinedMembership() async {
    if (await membershipBlocked) {
      throw StateError('Shop access was removed. Contact support.');
    }
    final credentials = await _ref
        .read(paystackCredentialsServiceProvider)
        .load();
    final status = await _ref
        .read(platformOnboardingGatewayProvider)
        .getClientStatus(
          baseUrl: credentials.baseUrl,
          apiKey: credentials.apiKey,
        );
    if (status.isOwner || status.shopId <= 0 || status.status == 'disabled') {
      throw StateError('An active invitation to an existing shop is required.');
    }
    // A new join starts from nothing: it may be a different shop from the one
    // whose license a previous membership followed, and access now comes from
    // that shop, so an old "your license ended" notice no longer applies.
    // (Not done in _writeMembership: that also runs on every routine
    // re-confirmation, which must not wipe a notice that is still true.)
    await _dropLease();
    await _ref.read(secureStorageProvider).delete(key: _lastEndKey);
    await _writeMembership(status.shopId);
  }

  Future<void> _dropLease() async {
    _leaseCountdown.reset();
    await _ref.read(secureStorageProvider).delete(key: _leaseKey);
  }

  Future<void> _writeMembership(int shopId) async {
    await _ref
        .read(secureStorageProvider)
        .write(
          key: _membershipKey,
          value: jsonEncode({
            'shopId': shopId,
            'deviceId': await _ref.read(syncMetadataProvider).deviceId(),
            'verifiedAt': _ref
                .read(clockProvider)
                .now()
                .toUtc()
                .toIso8601String(),
            'blocked': false,
          }),
        );
    _notifyAccessChanged();
  }

  Future<void> clearJoinedMembership() async {
    await _dropLease();
    await _ref.read(secureStorageProvider).delete(key: _membershipKey);
    _notifyAccessChanged();
  }

  void _notifyAccessChanged() {
    _ref.invalidate(hasCachedLicenseProvider);
    _ref.read(licenseChangeSignalProvider.notifier).bump();
  }

  /// A confirmed revocation (the shop owner used Connected Devices, this
  /// device switched shops, or the server otherwise genuinely ended its
  /// membership - never just a network hiccup, see verifyJoinedMembership's
  /// PaystackOfflineException branch, which calls _notifyAccessChanged
  /// instead of this) wipes this device back to a fresh-install state:
  /// every business table, the platform registration, and the
  /// membership record itself. That's a deliberate change from the
  /// previous "mark blocked, keep the data, tell them to contact
  /// support" design - a device that's been cut off from a shop has no
  /// legitimate further use for that shop's data, and the whole point
  /// of "Connected Devices" revoke is that the device is gone for good,
  /// not parked in a locked half-state. Fully deleting the membership
  /// key (not just flagging it) also means a device that separately
  /// holds its own genuinely-activated license - a real, independent
  /// grant of access, not the joined-shop membership being revoked
  /// here - still works normally afterward via hasValidCachedLicense,
  /// exactly as clearJoinedMembership already preserves for a voluntary
  /// leave; only the joined-shop membership and its data are cleared.
  Future<void> _blockMembership(
    Map<String, dynamic> membership, {
    bool confirmedByServer = false,
  }) async {
    if (confirmedByServer) return _removedFromShop();
    await _ref.read(appDatabaseProvider).resetForFreshStart();
    await _ref.read(paystackCredentialsServiceProvider).clearRegistration();
    await _dropLease();
    await _ref.read(secureStorageProvider).delete(key: _membershipKey);
    await _ref.read(sessionProvider.notifier).logout();
    _notifyAccessChanged();
  }

  Future<void>
  verifyJoinedMembership() => _ref.read(syncServiceProvider).exclusive(
    () async {
      if (await _ref.read(syncServiceProvider).hasPendingShopChange) return;
      final membership = await _membership();
      if (membership == null || membership['blocked'] == true) return;
      final credentials = await _ref
          .read(paystackCredentialsServiceProvider)
          .load();
      if (!credentials.isConfigured) {
        await _blockMembership(membership);
        return;
      }
      try {
        final status = await _ref
            .read(platformOnboardingGatewayProvider)
            .getClientStatus(
              baseUrl: credentials.baseUrl,
              apiKey: credentials.apiKey,
            );
        if (status.shopId != membership['shopId'] ||
            status.status == 'disabled') {
          await _blockMembership(
            membership,
            confirmedByServer: status.status == 'disabled',
          );
        } else {
          await _writeMembership(status.shopId);
          // The platform also knows what the shop's main device reported about
          // the shop's license: follow it, over the internet as over the LAN.
          try {
            await _followShopLicense(status);
          } catch (_) {
            // Never allowed to break the membership check.
          }
        }
      } on PaystackOfflineException {
        _notifyAccessChanged();
      } on PaystackException catch (e) {
        if (e.statusCode == 401 || e.statusCode == 403) {
          await _blockMembership(membership, confirmedByServer: true);
        } else {
          _notifyAccessChanged();
        }
      }
    },
  );

  /// A device that did not join by invite (it founded the shop, or holds a license of its own - e.g. the former main
  /// device after a handover) has no membership for [verifyJoinedMembership] to check, so a removal used to leave it
  /// signed in with every sync refused: "remaining logged in but doing nothing" (owner, 2026-12-30). Once the sync
  /// has been refused (401/403 - see [SyncService.takeRefusal]) the shop's server is asked directly, and a device it
  /// no longer knows is taken out exactly like a removed joined device ([_removedFromShop]). Any other answer (a
  /// refusal for another reason, offline) changes nothing.
  Future<void> _checkStillInShop() async {
    final sync = _ref.read(syncServiceProvider);
    if (!sync.takeRefusal()) return;
    await sync.exclusive(() async {
      if (await _membership() != null) return;
      if (await sync.hasPendingShopChange) return;
      final credentials = await _ref
          .read(paystackCredentialsServiceProvider)
          .load();
      if (!credentials.isConfigured) return;
      try {
        final status = await _ref
            .read(platformOnboardingGatewayProvider)
            .getClientStatus(
              baseUrl: credentials.baseUrl,
              apiKey: credentials.apiKey,
            );
        if (status.status == 'disabled') await _removedFromShop();
      } on PaystackException catch (e) {
        // Only the shop server's own refusal ({"status": false, ...} from its device check) decides: a firewall or
        // proxy in front of it answering 401/403 must never wipe a shop's device.
        if ((e.statusCode == 401 || e.statusCode == 403) &&
            e.body?['status'] == false) {
          await _removedFromShop();
        }
      } catch (_) {
        // Offline or a server fault: nothing is decided. The next refused sync asks again.
      }
    });
  }

  /// The shop's server confirmed this device is out of its shop. Owner, 2026-12-30: "after a device is revoked from
  /// the main shop make it return to the payments page instead of remaining logged in but doing nothing". So, for
  /// every kind of device: the shop's data is wiped (it belongs to the shop, and everything this device sent is on
  /// the server), the registration and any shop license it followed are dropped, whoever was signed in is signed
  /// out, and a license of its own is put away too - it lands on the activation (payments) screen, which says why.
  /// A paid license is not lost: it is still the owner's at the license server ("Already paid? Restore my license",
  /// or "Move paid license to this device" on the shop's new main device). The device gets a fresh identity: the
  /// old one is disabled on the shop's server for good and would stop it from ever joining or signing in again.
  Future<void> _removedFromShop() async {
    final storage = _ref.read(secureStorageProvider);
    final database = _ref.read(appDatabaseProvider);
    await database.resetForFreshStart();
    await _ref.read(paystackCredentialsServiceProvider).clearRegistration();
    await _dropLease();
    await storage.delete(key: _membershipKey);
    await storage.delete(key: shopSigninOfferKey);
    await _ref.read(sessionProvider.notifier).logout();
    await database.regenerateDeviceIdentity();
    await _clearLicense(
      storage,
      end: LicenseEnd(
        reason: LicenseEndReason.removedFromShop,
        noticedAt: _ref.read(clockProvider).now(),
      ),
    );
  }

  Future<void> _resetQueue = Future.value();

  Future<void> _applyAuthenticatorReset(int generation) {
    final operation = _resetQueue.then((_) async {
      if (generation <= 0) return;
      final storage = _ref.read(secureStorageProvider);
      const marker = 'nexapos.authenticator.resetGeneration';
      final previous = int.tryParse(await storage.read(key: marker) ?? '') ?? 0;
      if (generation <= previous) return;
      for (final key in (await storage.readAll()).keys) {
        if (key.startsWith('nexapos.security.')) await storage.delete(key: key);
      }
      await storage.write(key: marker, value: '$generation');
    });
    _resetQueue = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> checkAuthenticatorReset() async {
    final token = await _ref.read(secureStorageProvider).read(key: _tokenKey);
    if (token == null) throw StateError('Activate this device first.');
    final result = await _ref
        .read(licenseGatewayProvider)
        .verify(baseUrl: licenseServerBaseUrl, activationToken: token);
    if (!result.valid) throw StateError('Renew the device license first.');
    await _applyAuthenticatorReset(result.authenticatorGeneration);
  }

  Future<void> authorizeSupport(String password) async {
    final token = await _ref.read(secureStorageProvider).read(key: _tokenKey);
    if (token == null) throw StateError('Activate this device first.');
    await _ref
        .read(licenseGatewayProvider)
        .redeemSupport(
          baseUrl: licenseServerBaseUrl,
          activationToken: token,
          deviceId: await _ref.read(syncMetadataProvider).deviceId(),
          password: password.trim(),
        );
  }

  Future<Result<void>> activate(String code) async {
    if (await membershipBlocked) {
      return const Result.failure(
        'This device was removed from its shop. Local records are retained. Contact support to recover them before setting up a new shop.',
      );
    }
    final trimmedCode = code.trim();
    if (trimmedCode.isEmpty) {
      return const Result.failure('Enter your license key.');
    }

    final deviceId = await _ref.read(syncMetadataProvider).deviceId();
    try {
      final result = await _ref
          .read(licenseGatewayProvider)
          .activate(
            baseUrl: licenseServerBaseUrl,
            code: trimmedCode,
            deviceId: deviceId,
          );
      final storage = _ref.read(secureStorageProvider);
      await storage.write(key: _tokenKey, value: result.token);
      // A bought license replaces the free trial, and its limits with it.
      await storage.delete(key: _trialKey);
      await _syncOwnCount(
        validUntil: result.validUntil,
        serverTime: result.serverTime,
        replace: true,
      );
      await _writeValidUntil(storage, result.validUntil);
      // Licensed again - the "your license ended" notice no longer applies.
      await storage.delete(key: _lastEndKey);
      // ...and the shop's joined devices are told (a renewal reaches them at once).
      unawaited(
        _reportShopLicense(
          state: 'active',
          validUntil: result.validUntil,
          stamp: _stampOf(result.serverTime),
        ),
      );
      _ref.invalidate(hasCachedLicenseProvider);
      _ref.read(licenseChangeSignalProvider.notifier).bump();
      return const Result.ok(null);
    } on LicenseOfflineException {
      return const Result.failure(
        'Could not reach the license server. Check your internet connection and try again.',
      );
    } on LicenseException catch (e) {
      return Result.failure(e.message);
    }
  }

  /// Starts this device's free trial (owner, 2026-12-04): a few hours of
  /// NexaPOS, once per device. The license server hands out a trial as a
  /// license key bound to this device, so from here on it is held, counted
  /// down, checked and locked exactly like a bought license - plus the trial
  /// flag that keeps the shop to one device and cash only (see [trialLimitsApply]).
  /// Not reported to the platform as the shop's license, and never shared.
  Future<Result<void>> startTrial() async {
    if (await membershipBlocked) {
      return const Result.failure(
        'This device was removed from its shop. Local records are retained. Contact support to recover them before setting up a new shop.',
      );
    }
    if (await hasValidCachedLicense()) {
      return const Result.failure('This device already has a license.');
    }
    final fingerprint = _ref.read(trialDeviceFingerprintProvider);
    try {
      final result = await _ref
          .read(licenseGatewayProvider)
          .startTrial(
            baseUrl: licenseServerBaseUrl,
            deviceId: await _ref.read(syncMetadataProvider).deviceId(),
            machineKey: await fingerprint.machineKey(),
            platform: fingerprint.platform,
          );
      final storage = _ref.read(secureStorageProvider);
      // The flag first: a token without it would be taken for a bought license.
      await storage.write(key: _trialKey, value: '1');
      await storage.write(key: _tokenKey, value: result.token);
      await _syncOwnCount(
        validUntil: result.validUntil,
        serverTime: result.serverTime,
        replace: true,
      );
      await _writeValidUntil(storage, result.validUntil);
      await storage.write(key: _trialUsedKey, value: '1');
      await storage.delete(key: _lastEndKey);
      _notifyAccessChanged();
      return const Result.ok(null);
    } on LicenseOfflineException {
      return const Result.failure(
        'Could not reach the license server. Check your internet connection and try again.',
      );
    } on LicenseException catch (e) {
      return Result.failure(e.message);
    }
  }

  /// True while the license this device holds is its free trial.
  Future<bool> isOnTrial() async {
    final storage = _ref.read(secureStorageProvider);
    if (await storage.read(key: _trialKey) != '1') return false;
    final token = await storage.read(key: _tokenKey);
    return token != null && token.isNotEmpty;
  }

  /// The free trial's limits apply: one device (no invite codes) and cash only
  /// (no M-Pesa prompt, card or till payments). Not for a device that joined a
  /// licensed shop while its own trial runs - that shop's license counts there.
  Future<bool> trialLimitsApply() async =>
      await isOnTrial() && !await isJoinedMember;

  /// The time left on the free trial, as this device counts it; null when it
  /// is not on one.
  Future<Duration?> trialRemaining() async {
    if (!await isOnTrial()) return null;
    final own = await _advanceOwn();
    if (own == null || own.neverExpires) return null;
    return own.isExpired ? Duration.zero : own.remaining;
  }

  /// This device has had its free trial (it is offered once; the license
  /// server refuses a second one anyway).
  Future<bool> get trialUsed async {
    final storage = _ref.read(secureStorageProvider);
    return await storage.read(key: _trialUsedKey) == '1' ||
        await storage.read(key: _trialKey) == '1';
  }

  /// Whether the activation screen offers the free trial: only on a device
  /// that has never had one and has never held a license of its own (the
  /// license server refuses both anyway), was not removed from a shop, and
  /// does not follow a shop it joined.
  Future<bool> get trialOffered async {
    if (await trialUsed) return false;
    if (await membershipBlocked) return false;
    if (await isJoinedMember) return false;
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) return false;
    return await _readLastEnd(storage) == null;
  }

  /// The offline-enforceable half of "is this device still licensed" -
  /// a cached token whose license has time left (or never expires) counts
  /// as licensed with zero network access required. This is what makes a
  /// license-duration expiry actually deactivate the app on schedule even
  /// if it never reaches the server again after activation - not just
  /// something verify() happens to reject next time it's reachable. The time
  /// left is counted by [LeaseCountdown], so changing the device's date and
  /// time cannot extend it (and cannot cut it short by mistake either).
  Future<bool> hasValidCachedLicense() async {
    final own = await _advanceOwn();
    return own != null && !own.isExpired;
  }

  /// The license state for the Settings > License screen. With [askServer]
  /// it first asks the license server (so a revoke or an extension made by
  /// the vendor shows up immediately, not on the next 15-second cycle) and
  /// falls back to what this device has saved when the server cannot be
  /// reached - the offline answer is the same one the app itself enforces.
  /// The server does not say WHY a license is invalid, but it does return
  /// the license's end date: an end date already past means it ran out, any
  /// other invalid answer means it was revoked.
  Future<LicenseStatus> currentStatus({bool askServer = true}) async {
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.read(key: _tokenKey);

    if (token == null || token.isEmpty) {
      final membership = await _membership();
      if (membership == null) {
        return const LicenseStatus(state: LicenseState.notActivated);
      }
      if (membership['blocked'] == true) {
        return const LicenseStatus(state: LicenseState.revoked);
      }
      final lease = await _advanceLease();
      return LicenseStatus(
        state: lease != null && lease.isExpired
            ? LicenseState.expired
            : LicenseState.joined,
        joinedVerifiedAt: DateTime.tryParse(
          membership['verifiedAt'] as String? ?? '',
        ),
        sharedRemaining: lease?.neverExpires == true ? null : lease?.remaining,
        sharedNeverExpires: lease?.neverExpires ?? false,
      );
    }

    final own = await _advanceOwn();
    final expiredLocally = own?.isExpired ?? false;
    final savedValidUntil = await _savedValidUntil(storage);
    final trial = await isOnTrial();

    if (askServer) {
      try {
        final result = await _ref
            .read(licenseGatewayProvider)
            .verify(baseUrl: licenseServerBaseUrl, activationToken: token);
        final now = _ref.read(clockProvider).now();
        // The server's own clock when it gave one; the device's only as a
        // fallback (a device whose date is wrong must not misjudge this).
        final trustedNow = result.serverTime ?? now;
        if (!result.valid) {
          return LicenseStatus(
            state: _ranOut(result.validUntil, trustedNow)
                ? LicenseState.expired
                : LicenseState.revoked,
            validUntil: result.validUntil ?? savedValidUntil,
            checkedWithServer: true,
            trial: result.trial ?? trial,
          );
        }
        // Time left as the server itself computes it, when it can; otherwise
        // this device's own count.
        Duration? left;
        if (result.validUntil != null && result.serverTime != null) {
          left = result.validUntil!.difference(result.serverTime!);
          if (left.isNegative) left = Duration.zero;
        }
        final ended = left != null ? left <= Duration.zero : expiredLocally;
        return LicenseStatus(
          state: ended ? LicenseState.expired : LicenseState.active,
          validUntil: result.validUntil,
          remaining:
              left ?? (result.validUntil == null ? null : own?.remaining),
          checkedWithServer: true,
          trial: result.trial ?? trial,
        );
      } on LicenseOfflineException {
        // Fall through to what is saved on this device.
      } on LicenseException {
        // Same: a server hiccup must not make a good license look bad.
      }
    }

    return LicenseStatus(
      state: expiredLocally ? LicenseState.expired : LicenseState.active,
      validUntil: savedValidUntil,
      remaining: own == null || own.neverExpires ? null : own.remaining,
      trial: trial,
    );
  }

  /// Called from app.dart's existing periodic sync timer - never called
  /// from a blocking UI path (checkout must never wait on this).
  /// Checks the offline-enforceable expiry FIRST, regardless of
  /// connectivity, so a license-duration expiry is caught within one
  /// timer cycle even with zero internet access, not just incidentally
  /// whenever the next navigation happens to re-run the redirect guard.
  /// Beyond that, any failure to reach the server is deliberately
  /// swallowed and leaves the cached activation alone; only an explicit
  /// {valid:false} from a server that WAS reached (revoked, or the
  /// server's own valid_until check agrees it's expired) clears the
  /// cached token and locks the app back to the activation screen.
  Future<void> backgroundVerify() async {
    await verifyJoinedMembership();
    await _checkStillInShop();
    await _enforceLease();
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.read(key: _tokenKey);
    if (token == null || token.isEmpty) {
      // A license that ended and was cleared: keep telling the platform until it
      // has heard (a no-op once it has, and for a device that never held one).
      unawaited(_reportEndedLicense());
      return;
    }

    // A count that has run out ends the license - unless the server can be
    // reached: its answer wins. That is what saves a device whose date was
    // jumped far forward (the count cannot tell that from a long sleep, see
    // LeaseCountdown) and one whose license was renewed while it was offline.
    final countRanOut = await _ownExpired();

    try {
      final result = await _ref
          .read(licenseGatewayProvider)
          .verify(baseUrl: licenseServerBaseUrl, activationToken: token);
      if (!result.valid) {
        final now = _ref.read(clockProvider).now();
        final saved = await _savedValidUntil(storage);
        final ranOut = _ranOut(result.validUntil, result.serverTime ?? now);
        final wasTrial = result.trial ?? await isOnTrial();
        await _clearLicense(
          storage,
          end: LicenseEnd(
            reason: !ranOut
                ? LicenseEndReason.revoked
                : wasTrial
                ? LicenseEndReason.trialEnded
                : LicenseEndReason.expired,
            validUntil: result.validUntil ?? saved,
            noticedAt: now,
            stamp: _stampOf(result.serverTime),
          ),
        );
        unawaited(_reportEndedLicense());
        return;
      }
      // Re-anchors the count on what the server just said (its own clock
      // against the license's end date), which also wipes out whatever error
      // this device's counting picked up while it was out of contact. Must run
      // BEFORE the saved end date is overwritten below: without a server clock
      // it works out an extension from the old and new end dates.
      await _syncOwnCount(
        validUntil: result.validUntil,
        serverTime: result.serverTime,
        replace: false,
      );
      if (countRanOut) {
        if (await _ownExpired()) {
          // The server calls the license valid but sent no clock to count
          // from, so the count cannot be put right.
          await _clearLicense(
            storage,
            end: await _endFromSavedLicense(storage),
          );
          return;
        }
        // Back in business: let the guard that may already have locked the
        // screen look again.
        _ref.invalidate(hasCachedLicenseProvider);
        _ref.read(licenseChangeSignalProvider.notifier).bump();
      }
      // Keeps the locally-cached deadline in sync with the server's -
      // covers a vendor-side revoke/extend that changed valid_until
      // without this device needing to reactivate.
      await _writeValidUntil(storage, result.validUntil);
      // Whether this is a free trial, as the license server says (a server from
      // before the trial says nothing, and then nothing changes).
      final trial = result.trial;
      if (trial == true) {
        final wasFlagged = await storage.read(key: _trialKey) == '1';
        await storage.write(key: _trialKey, value: '1');
        await storage.write(key: _trialUsedKey, value: '1');
        if (!wasFlagged) _notifyAccessChanged();
      } else if (trial == false && await storage.read(key: _trialKey) != null) {
        await storage.delete(key: _trialKey);
        _notifyAccessChanged();
      }
      // What the shop's joined devices follow (only sent when it changed) -
      // never a free trial, which is not the shop's license.
      if (!await isOnTrial()) {
        unawaited(
          _reportShopLicense(
            state: 'active',
            validUntil: result.validUntil,
            stamp: _stampOf(result.serverTime),
          ),
        );
      }
      await _applyAuthenticatorReset(result.authenticatorGeneration);
    } on LicenseOfflineException {
      // No internet right now - stay licensed, try again next cycle. (Unless
      // the count has already run out: offline is exactly where that must be
      // enforced.)
      if (countRanOut) {
        await _clearLicense(storage, end: await _endFromSavedLicense(storage));
      }
    } on LicenseException {
      // Transient server-side error - stay licensed, try again next cycle.
      if (countRanOut) {
        await _clearLicense(storage, end: await _endFromSavedLicense(storage));
      }
    }
  }

  Future<LicenseLease?> _readOwn() async {
    final raw = await _ref.read(secureStorageProvider).read(key: _ownCountKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return LicenseLease.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeOwn(LicenseLease lease) async {
    _lastOwnWrite = _ref.read(monotonicClockProvider).elapsed();
    await _ref
        .read(secureStorageProvider)
        .write(key: _ownCountKey, value: jsonEncode(lease.toJson()));
  }

  /// The count of the license THIS device holds, brought up to date with the
  /// present, or null when it holds none. It is time left, counted by
  /// [LeaseCountdown], so a date change (back or forward) cannot extend it.
  /// A device activated before counting existed has only the license's end
  /// DATE saved; its count is started from that once, using the device's
  /// clock (the only clock it has), and corrected by the next server contact.
  Future<LicenseLease?> _advanceOwn() async {
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.read(key: _tokenKey);
    if (token == null || token.isEmpty) return null;
    if (_clockCorrection) return _frozenOwn;
    var saved = await _readOwn();
    if (saved == null) {
      final validUntil = await _savedValidUntil(storage);
      final now = _ref.read(clockProvider).now();
      saved = validUntil == null
          ? LicenseLease(
              remaining: Duration.zero,
              accountedAt: now,
              neverExpires: true,
            )
          : LicenseLease(
              remaining: _atLeastZero(validUntil.difference(now)),
              accountedAt: now,
            );
      await _writeOwn(saved);
    }
    // Once it has run out it stays run out, whatever the date does afterwards,
    // until the server (or a new activation) sets it again.
    if (saved.isExpired) return saved;
    final advanced = _ownCountdown.advance(saved);
    final last = _lastOwnWrite;
    final monotonicNow = _ref.read(monotonicClockProvider).elapsed();
    if (last == null ||
        monotonicNow - last >= const Duration(seconds: 5) ||
        (advanced.isExpired && !saved.isExpired)) {
      await _writeOwn(advanced);
    }
    return advanced;
  }

  Duration _atLeastZero(Duration value) =>
      value.isNegative ? Duration.zero : value;

  Future<bool> _ownExpired() async {
    final own = await _advanceOwn();
    return own != null && own.isExpired;
  }

  /// Sets this device's count from what the license server just told it.
  ///  * With the server's own clock: time left = end date - server time. Real
  ///    time, independent of this device's date - so contact with the server
  ///    always puts the count right, whatever the date on this device did.
  ///  * Without it (unusual - a proxy that strips the header, or a test): a
  ///    brand-new activation can only use this device's clock; a routine check
  ///    changes nothing except to carry an EXTENSION, worked out as the
  ///    difference between the old and the new end date - never from the
  ///    device's clock, which is exactly what a rollback would corrupt.
  Future<void> _syncOwnCount({
    required DateTime? validUntil,
    required DateTime? serverTime,
    required bool replace,
  }) async {
    final now = _ref.read(clockProvider).now();
    LicenseLease? next;
    final stamp = serverTime?.millisecondsSinceEpoch;
    if (validUntil == null) {
      next = LicenseLease(
        remaining: Duration.zero,
        accountedAt: now,
        neverExpires: true,
        stamp: stamp,
      );
    } else if (serverTime != null) {
      next = LicenseLease(
        remaining: _atLeastZero(validUntil.difference(serverTime)),
        accountedAt: now,
        stamp: stamp,
      );
    } else if (replace || await _readOwn() == null) {
      next = LicenseLease(
        remaining: _atLeastZero(validUntil.difference(now)),
        accountedAt: now,
      );
    } else {
      final own = await _advanceOwn();
      final previous = await _savedValidUntil(_ref.read(secureStorageProvider));
      if (own != null &&
          !own.neverExpires &&
          previous != null &&
          validUntil.isAfter(previous)) {
        next = own.copyWith(
          remaining: own.remaining + validUntil.difference(previous),
        );
      }
    }
    if (next == null) return;
    await _writeOwn(next);
    _ownCountdown
      ..reset()
      ..advance(next);
  }

  Future<void> _writeValidUntil(
    FlutterSecureStorage storage,
    DateTime? validUntil,
  ) async {
    if (validUntil == null) {
      await storage.delete(key: _validUntilKey);
    } else {
      await storage.write(
        key: _validUntilKey,
        value: validUntil.toIso8601String(),
      );
    }
  }

  /// True when [validUntil] is a real end date that has already passed.
  bool _ranOut(DateTime? validUntil, DateTime now) =>
      validUntil != null && !validUntil.isAfter(now);

  Future<DateTime?> _savedValidUntil(FlutterSecureStorage storage) async {
    final raw = await storage.read(key: _validUntilKey);
    return raw == null || raw.isEmpty ? null : DateTime.tryParse(raw);
  }

  /// The notice for a license whose own count has run out. The end date shown
  /// is the one the server gave (a calendar date, correct whatever this
  /// device's clock says).
  Future<LicenseEnd> _endFromSavedLicense(FlutterSecureStorage storage) async {
    return LicenseEnd(
      reason: await storage.read(key: _trialKey) == '1'
          ? LicenseEndReason.trialEnded
          : LicenseEndReason.expired,
      validUntil: await _savedValidUntil(storage),
      noticedAt: _ref.read(clockProvider).now(),
      stamp: _stampOf(null),
    );
  }

  /// A statement's stamp: the license server's clock when it gave one, this
  /// device's otherwise.
  int _stampOf(DateTime? serverTime) =>
      (serverTime ?? _ref.read(clockProvider).now()).millisecondsSinceEpoch;

  /// What the activation screen shows about a license that stopped counting,
  /// or null when there is nothing to say (never licensed, or licensed and
  /// well). Works in the short gap before [backgroundVerify] has cleared an
  /// expired license too - the app is already on the activation screen then,
  /// and this answers from what is saved without changing anything.
  Future<LicenseEnd?> endedLicense() async {
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) {
      return await _ownExpired() ? _endFromSavedLicense(storage) : null;
    }
    // A joined device whose shop's license has run out: explained right away,
    // even before the background check has had a chance to record it.
    final recorded = await _readLastEnd(storage);
    final lease = await _advanceLease();
    if (lease != null && lease.isExpired) {
      return recorded?.reason == LicenseEndReason.shopLicenseExpired
          ? recorded
          : LicenseEnd(
              reason: LicenseEndReason.shopLicenseExpired,
              noticedAt: _ref.read(clockProvider).now(),
            );
    }
    return recorded;
  }

  Future<LicenseEnd?> _readLastEnd(FlutterSecureStorage storage) async {
    final raw = await storage.read(key: _lastEndKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return LicenseEnd.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// [end] is written FIRST, so the activation screen it is about to lock the
  /// app onto already has something to say.
  Future<void> _clearLicense(
    FlutterSecureStorage storage, {
    LicenseEnd? end,
  }) async {
    if (end != null) {
      await storage.write(key: _lastEndKey, value: jsonEncode(end.toJson()));
    }
    await storage.delete(key: _tokenKey);
    await storage.delete(key: _trialKey);
    await storage.delete(key: _validUntilKey);
    await storage.delete(key: _ownCountKey);
    _ownCountdown.reset();
    _ref.invalidate(hasCachedLicenseProvider);
    _ref.read(licenseChangeSignalProvider.notifier).bump();
  }
}

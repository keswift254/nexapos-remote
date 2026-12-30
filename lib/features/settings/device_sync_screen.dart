import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/is_web.dart';
import '../../core/providers.dart';
import '../../data/payments/paystack_gateway.dart' show PaystackException;
import '../../data/payments/platform_http_client.dart'
    show PaystackOfflineException, nexaposPlatformBaseUrl;
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../data/sync/lan_discovery.dart';
import '../../domain/entities/paystack_credentials.dart';
import '../../domain/services/paystack_credentials_service.dart';
import '../../domain/services/sync_service.dart';
import '../../domain/services/lan_sync_service.dart';
import '../../domain/services/license_service.dart';
import '../../domain/services/auth_service.dart';
import '../../domain/services/device_reconnect_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/shop_safety_service.dart';
import '../../domain/services/sensitive_action_service.dart';
import '../../domain/services/shop_signin_service.dart';
import 'sensitive_action_dialog.dart';
import 'save_recovery.dart';
import '../../app.dart' show hasAnyUsersProvider;
import '../dashboard/dashboard_screen.dart' show dashboardDataProvider;
import '../checkout/cart_notifier.dart';
import '../checkout/held_sales_notifier.dart';
import '../../domain/services/pending_sales_notifier.dart';
import 'payment_settings_screen.dart' show currentPaymentCredentialsProvider;
import 'sync_health_banner.dart';
import '../licensing/free_trial.dart';

/// Reachable on its own from the dashboard's Settings menu - deliberately
/// NOT nested inside Payment Settings the way device sync used to be. A
/// shop that only wants multiple devices sharing sales/inventory/reports,
/// with no interest in Paystack at all, used to have to go find "Payment
/// Settings" and register through a form that only talked about accepting
/// payments to reach this. Registration itself (baseUrl + api_key from
/// register_device) is unchanged and still shared with Payment Settings -
/// this is a reachability/framing fix, not a new backend concept.
class DeviceSyncScreen extends ConsumerStatefulWidget {
  const DeviceSyncScreen({super.key, this.joinOnly = false});
  final bool joinOnly;

  @override
  ConsumerState<DeviceSyncScreen> createState() => _DeviceSyncScreenState();
}

class _DeviceSyncScreenState extends ConsumerState<DeviceSyncScreen> {
  final _deviceLabelController = TextEditingController();
  final _manualCodeController = TextEditingController();
  // Sign in with the shop's email + authenticator code (2.1.28).
  final _signinEmailController = TextEditingController();
  final _signinCodeController = TextEditingController();
  Future<ShopSigninStatus>? _signinStatus;
  bool _changingSignin = false;

  bool _joinExisting = false;
  bool _submitting = false;
  bool _scanning = false;
  List<DiscoveredHost> _discovered = const [];
  LanHostScanner? _scanner;
  StreamSubscription<List<DiscoveredHost>>? _scanSub;

  LanHostAdvertiser? _advertiser;
  InviteResult? _generatedInvite;
  DashboardCode? _dashboardCode;
  bool _makingDashboardCode = false;
  Timer? _countdownTimer;
  Duration? _timeRemaining;
  bool _generating = false;

  bool _scanningOther = false;
  List<DiscoveredHost> _discoveredOther = const [];
  LanHostScanner? _scannerOther;
  StreamSubscription<List<DiscoveredHost>>? _scanSubOther;
  final _manualCodeOtherController = TextEditingController();
  bool _submittingOther = false;
  bool _leaving = false;
  bool _resettingIdentity = false;
  String? _syncError;
  bool _sawHydrating = false;

  RegistrationLookup? _existingRegistration;

  @override
  void initState() {
    super.initState();
    _joinExisting = widget.joinOnly;
    _checkExistingRegistration();
  }

  /// Fired unconditionally on open, whether or not this device already
  /// looks configured - if it's already connected the result is simply
  /// unused (_buildConnectedView shows instead), and if it's not, this
  /// is what lets a device that lost its local api_key (but kept its own
  /// registrationSecret, which survives independently - see
  /// device_meta_table.dart) see what it was already registered as
  /// instead of only finding out via a 409 after typing something and
  /// submitting. Silently falls back to a blank form on any failure -
  /// offline, or genuinely nothing registered yet look identical here,
  /// and both mean "just show the normal form".
  Future<void> _checkExistingRegistration() async {
    try {
      final deviceId = await ref.read(syncMetadataProvider).deviceId();
      final registrationSecret = await ref
          .read(syncMetadataProvider)
          .registrationSecret();
      final lookup = await ref
          .read(platformOnboardingGatewayProvider)
          .lookupRegistration(
            baseUrl: nexaposPlatformBaseUrl,
            deviceId: deviceId,
            registrationSecret: registrationSecret,
          );
      if (!mounted || lookup == null) return;
      setState(() {
        _existingRegistration = lookup;
        if (_deviceLabelController.text.isEmpty) {
          _deviceLabelController.text = lookup.deviceLabel;
        }
      });
    } catch (_) {
      // Offline right now - _register()'s own recovery path still works
      // once connectivity is back, this just means no pre-fill/banner.
    }
  }

  @override
  void dispose() {
    _deviceLabelController.dispose();
    _manualCodeController.dispose();
    _signinEmailController.dispose();
    _signinCodeController.dispose();
    _manualCodeOtherController.dispose();
    _scanSub?.cancel();
    _scanner?.dispose();
    _scanSubOther?.cancel();
    _scannerOther?.dispose();
    _advertiser?.stop();
    _countdownTimer?.cancel();
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String _onboardingError(Object error) {
    if (error is PaystackOfflineException) {
      return error.timedOut
          ? 'The shop server did not answer in time. Check the connection and try again.'
          : 'Could not reach the shop server. Check this device\'s connection and try again.';
    }
    return error is PaystackException ? error.message : '$error';
  }

  // --- First-time registration (not yet connected to any server) ---

  Future<void> _startScanning() async {
    setState(() => _scanning = true);
    final scanner = LanHostScanner();
    _scanner = scanner;
    _scanSub = scanner.hosts.listen(
      (hosts) => setState(() => _discovered = hosts),
    );
    await scanner.start();
  }

  Future<void> _stopScanning() async {
    await _scanSub?.cancel();
    await _scanner?.stop();
    _scanner = null;
    if (mounted) {
      setState(() {
        _scanning = false;
        _discovered = const [];
      });
    }
  }

  Future<void> _registerNewShop() async {
    final label = _deviceLabelController.text.trim();
    if (label.isEmpty) return _showMessage('Enter a label for this device.');
    await _register(baseUrl: nexaposPlatformBaseUrl, inviteCode: null);
  }

  // host.baseUrl is deliberately ignored - every device talks to the
  // same fixed nexaposPlatformBaseUrl now (see that constant's own
  // comment), LAN discovery only still matters for finding the invite
  // CODE nearby without having to type it.
  Future<void> _joinDiscovered(DiscoveredHost host) async {
    final label = _deviceLabelController.text.trim();
    if (label.isEmpty) {
      return _showMessage('Enter a label for this device first.');
    }
    await _register(baseUrl: nexaposPlatformBaseUrl, inviteCode: host.code);
  }

  /// This device is already known to the shop (see [_existingRegistration]):
  /// go straight back in, with no invite code. The work is in
  /// [DeviceReconnectService]; this only shows the outcome and, when the
  /// shop's data has to be downloaded first, waits for that like a fresh join.
  Future<void> _reconnect() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final result = await ref
          .read(deviceReconnectServiceProvider)
          .reconnect(deviceLabel: _deviceLabelController.text);
      ref.invalidate(currentPaymentCredentialsProvider);
      final needsDownload = result.when<bool?>(
        ok: (needsDownload) => needsDownload,
        failure: (message) {
          _showMessage(message);
          return null;
        },
      );
      if (needsDownload == null) return;
      await ref.read(lanSyncServiceProvider).refreshCredentials();
      if (needsDownload) {
        // Let the screen rebuild into the live download progress view instead of
        // sitting behind this button's spinner for however long it takes.
        if (mounted) setState(() => _submitting = false);
        while (mounted && await ref.read(syncServiceProvider).needsInitialPull) {
          await _safeSyncNow();
          if (!mounted) return;
          if (await ref.read(syncServiceProvider).needsInitialPull) {
            await Future<void>.delayed(hydratingSyncRetryInterval);
          }
        }
        if (!mounted) return;
      } else {
        await _safeSyncNow();
      }
      ref.invalidate(hasAnyUsersProvider);
      if (mounted) context.go('/');
    } catch (e) {
      _showMessage('$e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _joinManually() async {
    final label = _deviceLabelController.text.trim();
    if (label.isEmpty) return _showMessage('Enter a label for this device.');
    final code = _manualCodeController.text.trim();
    if (code.isEmpty) return _showMessage('Enter the invite code.');
    await _register(baseUrl: nexaposPlatformBaseUrl, inviteCode: code);
  }

  /// Joins the shop with its email and the authenticator code instead of an invite code (2.1.28).
  Future<void> _signInToShop() async {
    final label = _deviceLabelController.text.trim();
    if (label.isEmpty) return _showMessage('Enter a label for this device.');
    final email = _signinEmailController.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return _showMessage('Enter the email the shop\'s main device set for signing in.');
    }
    final code = _signinCodeController.text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      return _showMessage('Enter the 6-digit code from your authenticator app.');
    }
    await _register(
      baseUrl: nexaposPlatformBaseUrl,
      inviteCode: null,
      signIn: (email: email, code: code),
    );
  }

  Future<void> _register({
    required String baseUrl,
    required String? inviteCode,
    ({String email, String code})? signIn,
  }) async {
    final joining = inviteCode != null || signIn != null;
    if (widget.joinOnly &&
        signIn == null &&
        (inviteCode == null || inviteCode.trim().isEmpty)) {
      return;
    }
    if (await ref.read(licenseServiceProvider).membershipBlocked) {
      _showMessage(
        'Shop access ended. Contact support to recover the retained local records.',
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      await ref.read(syncServiceProvider).exclusive(() async {
        if (joining && await ref.read(authServiceProvider).hasAnyUsers()) {
          throw StateError(
            'Reconnect the existing shop first, then use Switch shop to preserve a recovery backup.',
          );
        }
        final deviceId = await ref.read(syncMetadataProvider).deviceId();
        final registrationSecret = await ref
            .read(syncMetadataProvider)
            .registrationSecret();
        final registration = await ref
            .read(platformOnboardingGatewayProvider)
            .registerDevice(
              baseUrl: baseUrl,
              deviceId: deviceId,
              deviceLabel: _deviceLabelController.text.trim(),
              registrationSecret: registrationSecret,
            );
        await ref
            .read(paystackCredentialsServiceProvider)
            .save(
              PaystackCredentials(
                baseUrl: baseUrl,
                apiKey: registration.apiKey,
                currency: 'KES',
                defaultEmail: '',
              ),
            );
        ShopSigninJoin? signedIn;
        if (joining) {
          final status = await ref
              .read(platformOnboardingGatewayProvider)
              .getClientStatus(baseUrl: baseUrl, apiKey: registration.apiKey);
          await ref.read(syncServiceProvider).prepareInitialJoin(status.shopId);
          if (signIn != null) {
            signedIn = await ref
                .read(platformOnboardingGatewayProvider)
                .shopSigninJoin(
                  baseUrl: baseUrl,
                  apiKey: registration.apiKey,
                  email: signIn.email,
                  code: signIn.code,
                );
          } else {
            await ref
                .read(platformOnboardingGatewayProvider)
                .joinShop(
                  baseUrl: baseUrl,
                  apiKey: registration.apiKey,
                  inviteCode: inviteCode!,
                );
          }
          // registerDevice initially put this new client in a temporary shop.
          // Replace that temporary shop's cached LAN key immediately after the
          // server moves the device into the invited shop. Without this, cloud
          // sync succeeds but encrypted LAN announcements are silently rejected.
          await ref.read(lanSyncServiceProvider).refreshCredentials();
          await ref.read(licenseServiceProvider).confirmJoinedMembership();
          if (signedIn != null && signIn != null) {
            // Asked on the sign-in screen once the shop's data is here (see offerMainDevice).
            await ref.read(shopSigninServiceProvider).saveOffer(signedIn, signIn.email);
          }
        }
        await ref
            .read(paystackCredentialsServiceProvider)
            .saveDeviceLabel(_deviceLabelController.text.trim());
      });
      ref.invalidate(currentPaymentCredentialsProvider);
      if (signIn != null) _signinCodeController.clear();
      _showMessage(
        joining
            ? 'Connected - your data will sync with the rest of that shop shortly.'
            : 'This device is now set up as its own shop.',
      );
      if (joining) {
        // Let this screen rebuild into _buildJoinOnlyView's live,
        // per-record progress view (gated on needsInitialPull, which
        // prepareInitialJoin above just set true) instead of sitting
        // behind this button's own spinner icon for however long the
        // initial hydration actually takes - previously this awaited a
        // single _safeSyncNow() call, right here, before the UI ever
        // showed anything beyond "Join" with a spinner on it, for the
        // whole duration (confirmed for real: a slow first sync made
        // this look completely frozen for a very long time).
        if (mounted) setState(() => _submitting = false);
        // _safeSyncNow() never throws (it catches its own errors into
        // _syncError for the progress view to show) and one call only
        // ever attempts one sync cycle, which is NOT guaranteed to
        // finish the whole initial pull if a page request times out
        // partway through - looping here until needsInitialPull
        // actually clears is what the previous single-await version
        // was missing: it unconditionally moved on to context.go('/')
        // after just one attempt, whether or not that attempt actually
        // finished, which is what let a still-unsynced device reach the
        // dashboard only to have app.dart's own redirect guard bounce it
        // straight back out to activation/login once it noticed access
        // couldn't actually be verified yet.
        while (mounted && await ref.read(syncServiceProvider).needsInitialPull) {
          await _safeSyncNow();
          if (!mounted) return;
          if (await ref.read(syncServiceProvider).needsInitialPull) {
            await Future<void>.delayed(hydratingSyncRetryInterval);
          }
        }
        if (!mounted) return;
      } else {
        await _safeSyncNow();
      }
      ref.invalidate(hasAnyUsersProvider);
      // _register only ever runs from _buildRegisterView, i.e. while
      // this device wasn't configured yet - that's also exactly the
      // condition app.dart's mandatory /device-sync gate checks, so a
      // fresh registration needs an explicit nudge forward (to /setup,
      // in practice) rather than sitting on the connected view that now
      // renders here until something else happens to navigate.
      if (mounted) context.go('/');
    } catch (e) {
      // A join that fails part-way (an expired or already-used invite code is
      // the usual reason) must not strand this device on "waiting for the
      // shop's data": prepareInitialJoin already marked it as joining. Undo
      // that if the server confirms the join never happened.
      if (joining) {
        try {
          await ref.read(syncServiceProvider).reconcileFailedInitialJoin();
        } catch (_) {}
      }
      ref.invalidate(currentPaymentCredentialsProvider);
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // --- Already connected: add another device, or join a different shop ---

  Future<void> _generateInvite(PaystackCredentials credentials) async {
    // The free trial is for this one device (owner, 2026-12-04; the shop's server refuses the code anyway).
    var trialLimits = false;
    try {
      trialLimits = await ref.read(licenseServiceProvider).trialLimitsApply();
    } catch (_) {}
    if (!mounted) return;
    if (trialLimits) {
      _showMessage(freeTrialOneDeviceMessage);
      return;
    }
    final approval = await requestSensitiveApproval(
      context,
      action: 'Invite a device',
    );
    if (approval == null) return;
    setState(() => _generating = true);
    try {
      await ref
          .read(sensitiveActionProvider)
          .consume(approval, 'Invite a device');
      final invite = await ref
          .read(platformOnboardingGatewayProvider)
          .generateInvite(
            baseUrl: credentials.baseUrl,
            apiKey: credentials.apiKey,
          );
      if (!mounted) return;
      setState(() => _generatedInvite = invite);
      _startCountdown(invite.expiresAt);
      // LAN broadcast needs a raw UDP socket, which a browser tab can
      // never open - the generated code is still fully valid, it just
      // can't be auto-discovered from this device; the joining side's
      // manual-entry path covers it either way (see the scan buttons'
      // own isWeb guard just above).
      if (!isWeb) {
        final label = await ref
            .read(paystackCredentialsServiceProvider)
            .loadDeviceLabel();
        final advertiser = LanHostAdvertiser();
        _advertiser = advertiser;
        await advertiser.start(
          deviceLabel: label.isEmpty ? 'NexaPOS shop' : label,
          baseUrl: credentials.baseUrl,
          code: invite.code,
        );
      }
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  // --- Owner dashboard code (2026-12-25): made once, never expires, links one dashboard once ---

  Future<void> _makeDashboardCode(PaystackCredentials credentials) async {
    final gateway = ref.read(platformOnboardingGatewayProvider);
    setState(() => _makingDashboardCode = true);
    try {
      // Asked first: a till that is not the main device hears so before any password, and an unused code is not
      // cancelled without the owner saying so.
      final status = await gateway.dashboardCodeStatus(
        baseUrl: credentials.baseUrl,
        apiKey: credentials.apiKey,
      );
      if (!mounted) return;
      if (status.waiting) {
        final made = _shortDate(status.madeAt);
        final replace = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Make a new code?'),
            content: Text(
              'This shop already has an owner dashboard code that has not been used'
              '${made.isEmpty ? '' : ' (made $made)'}. A new code cancels it: the old one will stop working.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Keep the old code'),
              ),
              FilledButton(
                key: const Key('dashboard-code-replace'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Make a new code'),
              ),
            ],
          ),
        );
        if (replace != true || !mounted) return;
      }
      final approval = await requestSensitiveApproval(
        context,
        action: 'Make owner dashboard code',
      );
      if (approval == null || !mounted) return;
      await ref
          .read(sensitiveActionProvider)
          .consume(approval, 'Make owner dashboard code');
      final code = await gateway.makeDashboardCode(
        baseUrl: credentials.baseUrl,
        apiKey: credentials.apiKey,
      );
      if (!mounted) return;
      setState(() => _dashboardCode = code);
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _makingDashboardCode = false);
    }
  }

  /// "2026-12-25 10:15:21" (UTC, as the server sends it) as a local DD-MM-YYYY date; '' when unreadable.
  static String _shortDate(String utc) {
    final parsed = DateTime.tryParse('${utc.trim().replaceFirst(' ', 'T')}Z');
    if (parsed == null) return '';
    final local = parsed.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.day)}-${two(local.month)}-${local.year}';
  }

  void _startCountdown(String expiresAt) {
    _countdownTimer?.cancel();
    // expires_at comes back as a MySQL UTC datetime string ("2026-08-22
    // 11:18:28"), not ISO8601 - space instead of 'T', no zone suffix.
    final expiry = DateTime.tryParse('${expiresAt.replaceFirst(' ', 'T')}Z');
    if (expiry == null) return;
    void tick() {
      final remaining = expiry.difference(DateTime.now().toUtc());
      if (!mounted) return;
      setState(
        () => _timeRemaining = remaining.isNegative ? Duration.zero : remaining,
      );
      if (remaining.isNegative) {
        _countdownTimer?.cancel();
        _advertiser?.stop();
      }
    }

    tick();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
  }

  Future<void> _startScanningOther() async {
    setState(() => _scanningOther = true);
    final scanner = LanHostScanner();
    _scannerOther = scanner;
    _scanSubOther = scanner.hosts.listen(
      (hosts) => setState(() => _discoveredOther = hosts),
    );
    await scanner.start();
  }

  Future<void> _stopScanningOther() async {
    await _scanSubOther?.cancel();
    await _scannerOther?.stop();
    _scannerOther = null;
    if (mounted) {
      setState(() {
        _scanningOther = false;
        _discoveredOther = const [];
      });
    }
  }

  Future<void> _joinOther(
    PaystackCredentials credentials, {
    required String code,
  }) async {
    final approval = await requestSensitiveApproval(
      context,
      action: 'Switch shop',
    );
    if (approval == null || !mounted) return;
    setState(() => _submittingOther = true);
    try {
      final changed = await ref
          .read(shopSafetyProvider)
          .changeShop(
            approval: approval,
            credentials: credentials,
            inviteCode: code,
            saveRecovery: (archive) => saveRecoveryArchive(context, archive),
          );
      if (changed) await _afterShopChange();
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _submittingOther = false);
    }
  }

  /// A background sync failing right after a fresh join/register must
  /// never crash the screen that just successfully completed - matches
  /// how [SyncService.runSyncCycle] already swallows offline/network
  /// failures everywhere else it's called unawaited.
  Future<void> _safeSyncNow() async {
    if (mounted) setState(() => _syncError = null);
    try {
      await ref.read(licenseServiceProvider).verifyJoinedMembership();
      if (!await ref.read(licenseServiceProvider).hasAppAccess()) {
        throw const PaystackException(
          'Shop access could not be verified. Check the connection and retry.',
        );
      }
      await ref.read(syncServiceProvider).runSyncCycle();
      if (mounted) {
        setState(() => _syncError = ref.read(syncServiceProvider).lastError);
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _syncError = e is PaystackException ? e.message : 'Could not sync with the shop. Check your connection and retry.',
        );
      }
    }
  }

  /// leave_shop server-side hands this device a brand new, empty shop of
  /// its own (same api_key - no need to re-register), so the local half
  /// just has to match: wipe every business record and reset the sync
  /// cursors that belonged to the shop just left, then send the user
  /// through /setup again for the fresh shop (hasAnyUsersProvider is
  /// correctly false now, since users was part of the wipe) rather than
  /// leaving them sitting on this screen with a stale app state.
  Future<void> _leaveShop(PaystackCredentials credentials) async {
    // A device that JOINED this shop only ever holds a copy of what the
    // shop already has - unlike the device that founded it, which may be
    // the sole copy - so it gets a lighter exit: no per-device authenticator
    // step (leaving only resets this one device; it touches nothing shared)
    // and no encrypted backup (changeShop pushes any last unsent changes
    // instead, which serves the same purpose without the extra file/password).
    final isJoined = await ref.read(licenseServiceProvider).isJoinedMember;
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave this shop?'),
        content: Text(
          isJoined
              ? 'This device will start a new, empty shop and its local records will be removed. '
                    "The shop's own data is not affected - it already has everything this device does. "
                    'Enter your administrator password to continue.'
              : 'This device will start a new, empty shop. Administrator verification and an encrypted '
                    'recovery backup are required before its local records are removed. Keep the backup password.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continue to verification'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;
    final approval = await requestSensitiveApproval(
      context,
      action: 'Leave this shop',
      requireAuthenticator: !isJoined,
    );
    if (approval == null || !mounted) return;

    setState(() => _leaving = true);
    try {
      final changed = await ref
          .read(shopSafetyProvider)
          .changeShop(
            approval: approval,
            credentials: credentials,
            saveRecovery: (archive) => saveRecoveryArchive(context, archive),
            requireBackup: !isJoined,
          );
      if (changed) await _afterShopChange();
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  /// Escape hatch for a device_id that already has a server-side
  /// registration this app has no way back into (e.g. one old enough to
  /// predate registration_secret_hash existing at all - the ordinary
  /// secret-matched recovery in register_device has nothing to match
  /// against for those). Identity-only (AppDatabase.regenerateDeviceIdentity)
  /// leaves every real local table untouched - for a device whose local
  /// data still belongs to whatever it used to be registered as, that's
  /// the right default. Erasing data too reuses resetForFreshStart, the
  /// exact same wipe "leave this shop" already uses, for a device that
  /// wants an actual clean slate, not just a working registration -
  /// null means cancelled, false means identity only, true means both.
  Future<void> _resetDeviceIdentity() async {
    if (!mounted) return;
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset this device\'s identity?'),
        content: const Text(
          'Only use this if registering keeps failing with "already registered" and there\'s no way to reconnect '
          'to what it was registered as before. This gives the device a fresh identity to register with.\n\n'
          'Choose whether to keep this device\'s current products, sales, users, and settings, or erase them too '
          'so it starts as a completely fresh shop.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Reset identity only'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset identity + erase data'),
          ),
        ],
      ),
    );
    if (choice == null) return;

    if (!choice) {
      // Keeping the existing data under a brand-new identity only makes
      // sense when that data doesn't actually belong to another
      // registration - otherwise this device would look freshly
      // registered while still holding someone else's shop data. This
      // used to block the WHOLE reset outright whenever any data was
      // present, with no way forward even via "erase data too" (which
      // exists specifically to handle this) - confirmed for real: a
      // device the shop had disabled, still holding that shop's last-
      // synced data (the normal state for a device that was actually
      // used), could never reset at all.
      final db = ref.read(appDatabaseProvider);
      final records = await db
          .customSelect(
            'SELECT (SELECT COUNT(*) FROM users) + '
            '(SELECT COUNT(*) FROM products) + (SELECT COUNT(*) FROM sales) + '
            '(SELECT COUNT(*) FROM expenses) + (SELECT COUNT(*) FROM categories) + '
            '(SELECT COUNT(*) FROM stock_movements) + (SELECT COUNT(*) FROM payment_records) + '
            '(SELECT COUNT(*) FROM sale_items) AS count',
          )
          .getSingle();
      if (records.read<int>('count') > 0) {
        if (!mounted) return;
        _showMessage(
          'This device still holds shop data - choose "Reset identity + erase data" instead, reconnect to that shop, or contact its administrator.',
        );
        return;
      }
    }

    setState(() => _resettingIdentity = true);
    try {
      if (choice) {
        await ref.read(appDatabaseProvider).resetForFreshStart();
      }
      await ref.read(appDatabaseProvider).regenerateDeviceIdentity();
      if (!mounted) return;
      setState(() => _existingRegistration = null);
      _showMessage(
        choice
            ? 'Ready - this device is starting as a completely fresh shop. Try registering again.'
            : 'Ready - this device now has a fresh identity. Try registering again.',
      );
    } finally {
      if (mounted) setState(() => _resettingIdentity = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final credentialsAsync = ref.watch(currentPaymentCredentialsProvider);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => context.go(widget.joinOnly ? '/activate' : '/'),
        ),
        title: Text(widget.joinOnly ? 'Join a shop' : 'Sync & Invites'),
      ),
      body: credentialsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text('Failed to load: $error')),
        data: (credentials) => widget.joinOnly
            ? _buildJoinOnlyView(credentials)
            : credentials.isConfigured
            ? _buildConnectedView(credentials)
            : _buildRegisterView(),
      ),
    );
  }

  // business_name is only set once a shop's owner fills in Payment
  // Settings (save_settlement_details) - a shop that hasn't gotten
  // there yet, or was never meant to (no interest in Paystack), leaves
  // this null/empty, so the recovery banner needs a sensible fallback
  // rather than showing an empty pair of quotes.
  String get _existingShopName {
    final name = _existingRegistration?.businessName ?? '';
    return name.isEmpty ? 'that shop' : '"$name"';
  }

  Widget _buildRegisterView() {
    final existing = _existingRegistration;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Connect this device so it shares the same sales, inventory, and reports as the rest of your shop.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        if (existing != null) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: existing.isDisabled
                  ? Theme.of(context).colorScheme.errorContainer
                  : Theme.of(context).colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              existing.isDisabled
                  ? 'This device was disabled by $_existingShopName and can\'t reconnect with its current identity. '
                        'Ask that shop\'s owner if this is a mistake, or reinstall the app to set this device up fresh.'
                  : widget.joinOnly && existing.isOwner
                  ? 'This device is the owner of $_existingShopName - it was set up with a license key, not an '
                        'invite code, so it unlocks the same way. Tap below to go enter it.'
                  : widget.joinOnly
                  ? 'This device was already registered as "${existing.deviceLabel}" for $_existingShopName. '
                        'Tap Reconnect to go straight back in - no invite code needed.'
                  : 'This device was already registered as "${existing.deviceLabel}" for $_existingShopName. '
                        'Tap below to reconnect using that name, or change it first to update it.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 16),
        ],
        TextField(
          controller: _deviceLabelController,
          enabled: existing == null || (!existing.isDisabled && !existing.isOwner),
          decoration: const InputDecoration(
            labelText: 'Label for this device (e.g. your shop name or counter)',
          ),
        ),
        const SizedBox(height: 16),
        if (widget.joinOnly && existing != null && existing.isOwner) ...[
          FilledButton.icon(
            onPressed: () => context.go('/activate'),
            icon: const Icon(Icons.vpn_key),
            label: const Text('Enter my license key'),
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 8),
          Text(
            'Or join a different shop with an invite code',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 12),
        ] else if (widget.joinOnly && existing != null && !existing.isDisabled) ...[
          FilledButton.icon(
            onPressed: _submitting ? null : _reconnect,
            icon: _submitting ? _smallSpinner() : const Icon(Icons.login),
            label: Text('Reconnect to $_existingShopName'),
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 8),
          Text(
            'Or join a different shop with an invite code',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 12),
        ],
        if (!widget.joinOnly)
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Set up a new shop'),
                selected: !_joinExisting,
                onSelected: (_) => setState(() => _joinExisting = false),
              ),
              ChoiceChip(
                label: const Text('Join an existing shop'),
                selected: _joinExisting,
                onSelected: (_) => setState(() => _joinExisting = true),
              ),
            ],
          ),
        const SizedBox(height: 16),
        if (!_joinExisting) ...[
          FilledButton(
            onPressed: (_submitting || existing?.isDisabled == true)
                ? null
                : _registerNewShop,
            child: _submitting
                ? _smallSpinner()
                : const Text('Set up this device'),
          ),
        ] else ...[
          ..._buildSigninJoinSection(existing),
          Text(
            // LAN auto-discovery needs a raw UDP socket, which a browser
            // tab can never open - not a missing feature, a real platform
            // limit - so the scan option itself is hidden on web rather
            // than shown broken (see isWeb's own doc comment).
            isWeb
                ? 'Ask the shop for an invite code and enter it below - that works over the '
                      'internet from anywhere, no shared Wi-Fi needed.'
                : 'On the same Wi-Fi as the shop\'s other device? Scan below to find it automatically. '
                      'Otherwise, ask the shop for an invite code and enter it manually - that works over the '
                      'internet from anywhere, no shared Wi-Fi needed.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (!isWeb) ...[
            if (!_scanning)
              OutlinedButton.icon(
                onPressed: _startScanning,
                icon: const Icon(Icons.wifi_find_outlined),
                label: const Text('Scan for nearby devices'),
              )
            else ...[
              Row(
                children: [
                  const SizedBox(
                    height: 16,
                    width: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    _discovered.isEmpty
                        ? 'Scanning...'
                        : '${_discovered.length} found',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: _stopScanning,
                    child: const Text('Stop'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final host in _discovered)
                Card(
                  child: ListTile(
                    title: Text(
                      host.deviceLabel.isEmpty
                          ? 'Nearby shop'
                          : host.deviceLabel,
                    ),
                    trailing: FilledButton(
                      onPressed: (_submitting || existing?.isDisabled == true)
                          ? null
                          : () => _joinDiscovered(host),
                      child: const Text('Join'),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            const Divider(),
            const SizedBox(height: 8),
          ],
          Text(
            'Or enter the invite code manually',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _manualCodeController,
            decoration: const InputDecoration(labelText: 'Invite code'),
            textCapitalization: TextCapitalization.characters,
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: (_submitting || existing?.isDisabled == true)
                ? null
                : _joinManually,
            child: _submitting ? _smallSpinner() : const Text('Join'),
          ),
        ],
        const SizedBox(height: 24),
        // On the join screen this is the way out of being stuck as an owner
        // (or disabled, or registered for the wrong shop) without a reinstall:
        // it does not touch the old server-side registration at all, just gives
        // this device a new one to register fresh with, so the invite-code
        // field right above becomes usable again immediately.
        if (!widget.joinOnly || existing != null)
          Center(
            child: TextButton(
              onPressed: _resettingIdentity ? null : _resetDeviceIdentity,
              child: _resettingIdentity
                  ? _smallSpinner()
                  : Text(
                      widget.joinOnly
                          ? 'Reset this device and join a different shop'
                          : 'Registering keeps failing? Reset this device\'s identity',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
            ),
          ),
      ],
    );
  }

  /// "Sign in with the shop's email" on the join screen (2.1.28): no invite code, no trip to the main device.
  List<Widget> _buildSigninJoinSection(RegistrationLookup? existing) {
    final blocked = _submitting || existing?.isDisabled == true;
    return [
      Text(
        'Sign in with the shop\'s email',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      const SizedBox(height: 4),
      Text(
        'If the shop\'s main device turned on "Sign in on new devices" (Sync & Invites), enter that email and the '
        'code from your authenticator app. The shop\'s data comes to this device, and you will be asked whether '
        'to make it the main device.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 8),
      TextField(
        key: const Key('signin-email'),
        controller: _signinEmailController,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Shop email'),
      ),
      const SizedBox(height: 8),
      TextField(
        key: const Key('signin-code'),
        controller: _signinCodeController,
        keyboardType: TextInputType.number,
        maxLength: 7,
        decoration: const InputDecoration(
          labelText: 'Authenticator code',
          counterText: '',
        ),
        onSubmitted: (_) => blocked ? null : _signInToShop(),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('signin-join'),
        onPressed: blocked ? null : _signInToShop,
        icon: _submitting ? _smallSpinner() : const Icon(Icons.login),
        label: const Text('Sign in to the shop'),
      ),
      const SizedBox(height: 20),
      const Divider(),
      const SizedBox(height: 8),
      Text(
        'Or use an invite code from the main device',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      const SizedBox(height: 8),
    ];
  }

  // --- Sign in on new devices (2.1.28): the main device turns it on with an email and its authenticator ---

  Future<void> _turnOnSignin(PaystackCredentials credentials, ShopSigninStatus? current) async {
    final service = ref.read(shopSigninServiceProvider);
    setState(() => _changingSignin = true);
    try {
      // Asked first: a till that is not the main device hears so before any password.
      final status = await service.status(credentials: credentials);
      if (!mounted) return;
      final email = await showDialog<String>(
        context: context,
        builder: (_) => _SigninEmailDialog(
          initial: status.email.isNotEmpty ? status.email : current?.email ?? '',
        ),
      );
      if (email == null || !mounted) return;
      if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
        _showMessage('Enter a valid email address.');
        return;
      }
      final approval = await requestSensitiveApproval(
        context,
        action: turnOnShopSigninAction,
      );
      if (approval == null || !mounted) return;
      final updated = await service.turnOn(email: email, approval: approval, credentials: credentials);
      if (!mounted) return;
      setState(() => _signinStatus = Future.value(updated));
      _showMessage(
        'On. On the new device choose Join an existing shop and sign in with ${updated.email} and your authenticator code.',
      );
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _changingSignin = false);
    }
  }

  Future<void> _turnOffSignin(PaystackCredentials credentials) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Turn off sign-in on new devices?'),
        content: const Text(
          'The shop\'s email and authenticator code will no longer open this shop on a new device. Invite codes '
          'still work. You can turn it on again at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('signin-turn-off-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Turn off'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _changingSignin = true);
    try {
      await ref.read(shopSigninServiceProvider).turnOff(credentials: credentials);
      if (!mounted) return;
      setState(() => _signinStatus = Future.value(const ShopSigninStatus(enabled: false)));
      _showMessage('Sign-in on new devices is off.');
    } catch (e) {
      _showMessage(_onboardingError(e));
    } finally {
      if (mounted) setState(() => _changingSignin = false);
    }
  }

  Widget _buildSigninCard(PaystackCredentials credentials) {
    final future = _signinStatus ??= ref.read(shopSigninServiceProvider).status(credentials: credentials);
    return Card(
      key: const Key('shop-signin-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<ShopSigninStatus>(
          future: future,
          builder: (context, snapshot) {
            final status = snapshot.data;
            final error = snapshot.error;
            final notMain = error is PaystackException && error.statusCode == 403;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Sign in on new devices',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Move this shop to a new phone or PC without coming back to this device. Turn this on, then on '
                  'the new device choose Join an existing shop and sign in with the email and the code from the '
                  'authenticator you use here. The shop\'s data goes to the new device, and it asks whether to '
                  'become the main device - if it does, this device leaves the shop.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (snapshot.connectionState == ConnectionState.waiting)
                  const LinearProgressIndicator()
                else if (notMain)
                  Text(
                    'Only the shop\'s main device can turn this on.',
                    key: const Key('shop-signin-not-main'),
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else ...[
                  if (status != null)
                    Text(
                      status.enabled ? 'On - sign in with ${status.email}' : 'Off',
                      key: const Key('shop-signin-state'),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    )
                  else if (error != null)
                    Text(
                      'Could not check: ${_onboardingError(error)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('shop-signin-turn-on'),
                        onPressed: _changingSignin ? null : () => _turnOnSignin(credentials, status),
                        icon: const Icon(Icons.mail_lock_outlined),
                        label: Text(status?.enabled == true ? 'Change email' : 'Turn on'),
                      ),
                      if (status?.enabled == true)
                        TextButton(
                          key: const Key('shop-signin-turn-off'),
                          onPressed: _changingSignin ? null : () => _turnOffSignin(credentials),
                          child: const Text('Turn off'),
                        ),
                      if (status == null && error != null)
                        TextButton(
                          onPressed: () => setState(() => _signinStatus = null),
                          child: const Text('Try again'),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildDashboardCodeCard(PaystackCredentials credentials) {
    final code = _dashboardCode;
    return Card(
      key: const Key('dashboard-code-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Owner dashboard code',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'See this shop\'s sales from anywhere at nexapos.cc/dashboard. Make a code once and type it there '
              'under Link a shop. The code never expires and works only once. Making a new code cancels one '
              'that has not been used.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const Key('make-dashboard-code'),
              onPressed: _makingDashboardCode
                  ? null
                  : () => _makeDashboardCode(credentials),
              icon: const Icon(Icons.dashboard_outlined),
              label: Text(code == null ? 'Make dashboard code' : 'Make a new code'),
            ),
            if (code != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  children: [
                    SelectableText(
                      code.code,
                      key: const Key('dashboard-code-value'),
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Shown only now: copy it or write it down. It never expires and works once.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    TextButton.icon(
                      key: const Key('dashboard-code-copy'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: code.code));
                        if (mounted) _showMessage('Code copied.');
                      },
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copy code'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildConnectedView(PaystackCredentials credentials) {
    final invite = _generatedInvite;
    final remaining = _timeRemaining;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Sync status'),
          subtitle: Text(
            ref.read(syncServiceProvider).lastError ??
                (ref.read(syncServiceProvider).lastSuccess == null
                    ? 'No successful sync in this session.'
                    : 'Last successful sync: ${ref.read(syncServiceProvider).lastSuccess!.toLocal()}'),
          ),
          trailing: IconButton(
            tooltip: 'Sync now',
            icon: const Icon(Icons.sync),
            onPressed: (_leaving || _submittingOther)
                ? null
                : () async {
                    final wasJoining = await ref
                        .read(syncServiceProvider)
                        .needsInitialPull;
                    await _safeSyncNow();
                    if (mounted) ref.invalidate(syncNoticeProvider);
                    if (wasJoining &&
                        mounted &&
                        !await ref.read(syncServiceProvider).needsInitialPull) {
                      ref.invalidate(hasAnyUsersProvider);
                      if (mounted) context.go('/');
                    }
                    if (mounted) setState(() {});
                  },
          ),
        ),
        FutureBuilder<bool>(
          future: ref.read(syncServiceProvider).hasPendingShopChange,
          builder: (context, snapshot) => snapshot.data == true
              ? ListTile(
                  title: const Text('Interrupted shop change'),
                  subtitle: const Text(
                    'Sync is paused. The recovery backup contains the previous shop data.',
                  ),
                  trailing: TextButton(
                    onPressed: () => _resolveChange(credentials),
                    child: const Text('Resolve'),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        // Data waiting to upload for a long time: noted here, not on the dashboard.
        const SyncHealthBanner(),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Add another device',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Generate a code for another device to join this shop. On the same Wi-Fi, it\'s found '
                  'automatically; otherwise, share the code so it can be entered manually - joining works '
                  'over the internet from anywhere, no shared Wi-Fi needed.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (ref.watch(freeTrialLimitsProvider).value ?? false) ...[
                  const FreeTrialLockNote(message: freeTrialOneDeviceMessage),
                  const SizedBox(height: 8),
                ],
                OutlinedButton.icon(
                  key: const Key('generate-invite'),
                  onPressed: _generating || (ref.watch(freeTrialLimitsProvider).value ?? false)
                      ? null
                      : () => _generateInvite(credentials),
                  icon: const Icon(Icons.group_add_outlined),
                  label: const Text('Generate code'),
                ),
                if (invite != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      children: [
                        SelectableText(
                          invite.code,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                letterSpacing: 2,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          remaining == Duration.zero
                              ? 'Expired - generate a new one.'
                              : isWeb
                              ? 'Share this code with the other device - expires in '
                                    '${remaining?.inMinutes ?? 0}m ${remaining?.inSeconds.remainder(60) ?? 0}s'
                              : remaining == null
                              ? 'Broadcasting on this network - the other device should find it automatically.'
                              : 'Broadcasting - expires in ${remaining.inMinutes}m ${remaining.inSeconds.remainder(60)}s',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        _buildDashboardCodeCard(credentials),
        // An installed app only: only an installed app can be (or hand over) the main device.
        if (!isWeb) ...[
          const SizedBox(height: 16),
          _buildSigninCard(credentials),
        ],
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Join a different shop instead',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Only do this if this device should stop syncing with its current shop and switch to another one.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (!isWeb) ...[
                  if (!_scanningOther)
                    OutlinedButton.icon(
                      onPressed: _startScanningOther,
                      icon: const Icon(Icons.wifi_find_outlined),
                      label: const Text('Scan for nearby shops'),
                    )
                  else ...[
                    Row(
                      children: [
                        const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          _discoveredOther.isEmpty
                              ? 'Scanning...'
                              : '${_discoveredOther.length} found',
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: _stopScanningOther,
                          child: const Text('Stop'),
                        ),
                      ],
                    ),
                    for (final host in _discoveredOther)
                      Card(
                        child: ListTile(
                          title: Text(
                            host.deviceLabel.isEmpty
                                ? 'Nearby shop'
                                : host.deviceLabel,
                          ),
                          trailing: FilledButton(
                            onPressed: _submittingOther
                                ? null
                                : () =>
                                      _joinOther(credentials, code: host.code),
                            child: const Text('Join'),
                          ),
                        ),
                      ),
                  ],
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _manualCodeOtherController,
                  decoration: const InputDecoration(labelText: 'Invite code'),
                  textCapitalization: TextCapitalization.characters,
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _submittingOther
                      ? null
                      : () {
                          final code = _manualCodeOtherController.text.trim();
                          if (code.isEmpty) {
                            _showMessage('Enter the invite code.');
                            return;
                          }
                          _joinOther(credentials, code: code);
                        },
                  child: _submittingOther
                      ? _smallSpinner()
                      : const Text('Join'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Leave this shop',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Starts a new shop on this device after administrator password, authenticator code, '
                  'and a saved recovery backup. Other devices keep their existing records.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _leaving ? null : () => _leaveShop(credentials),
                  icon: Icon(
                    Icons.logout,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  label: _leaving
                      ? _smallSpinner()
                      : Text(
                          'Leave this shop',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _smallSpinner() => const SizedBox(
    height: 18,
    width: 18,
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  Future<void> _afterShopChange() async {
    if (!mounted) return;
    ref.read(cartProvider.notifier).clear();
    ref.read(heldSalesProvider.notifier).clearAll();
    ref.invalidate(pendingPaystackSalesProvider);
    // resetForFreshStart's bulk deletes DO fire dashboardChangeTicker
    // reactively, in principle - but a real report ("dashboard still
    // shows the old shop's sales/records until the app is fully closed
    // and reopened") showed that isn't reliable enough on its own here,
    // same lesson as the sale-completion sites already learned the hard
    // way (see dashboardData's own doc comment). Explicit invalidation
    // is the unconditionally-correct fix.
    ref.invalidate(dashboardDataProvider);
    await ref.read(sessionProvider.notifier).logout();
    // changeShop/leaveShop changes the server-side shop behind the same API
    // key. Never carry the old shop's LAN encryption key into the new shop.
    await ref.read(lanSyncServiceProvider).refreshCredentials();
    await _safeSyncNow();
    ref.invalidate(hasAnyUsersProvider);
    if (mounted) context.go('/');
  }

  Widget _buildJoinOnlyView(PaystackCredentials credentials) {
    return FutureBuilder<bool>(
      future: ref.read(syncServiceProvider).needsInitialPull,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          // A transient local read failing here must not strand this
          // screen on a spinner forever - see needsInitialPull's own
          // call site for why this is worth guarding against even
          // though the read itself has no obvious reason to fail.
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Could not check this device: ${snapshot.error}'),
                const SizedBox(height: 12),
                FilledButton.icon(
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                  onPressed: () => setState(() {}),
                ),
              ],
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.data == true) _sawHydrating = true;
        if (snapshot.data != true) {
          if (_sawHydrating) {
            // Hydration just finished on THIS screen instance a moment
            // ago - _register() is about to navigate away (context.go
            // after its own while-loop exits), but that navigation and
            // the router's own async redirect chain take a beat, and
            // this widget can rebuild for unrelated reasons (any watched
            // provider changing) before it lands. needsInitialPull alone
            // can't tell "hydration finished" apart from "hydration
            // never started" - both read false - so without this guard
            // any such rebuild fell through to the blank "join a shop"
            // form, which read as the join screen randomly reappearing
            // right before the app opened the login screen.
            return const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Connected - opening NexaPOS...'),
                ],
              ),
            );
          }
          return _buildRegisterView();
        }
        return ValueListenableBuilder<SyncProgress>(
          valueListenable: ref.read(syncServiceProvider).progress,
          builder: (context, progress, _) => Center(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        // Between retries progress.busy is false, but a
                        // real reason to still be here (the previous
                        // attempt's error/status) is worth more than a
                        // static placeholder - this screen used to fall
                        // back to "Initial shop sync" the instant a cycle
                        // finished, which read as frozen even mid-catch-up
                        // (real production catch-up happens in bursts of
                        // a few seconds separated by a retry wait, not one
                        // continuous download).
                        progress.busy
                            ? progress.message
                            : (_syncError ??
                                  ref.read(syncServiceProvider).lastError ??
                                  'Initial shop sync'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 16),
                      LinearProgressIndicator(
                        value: progress.total != null && progress.total! > 0
                            ? (progress.completed / progress.total!).clamp(
                                0.0,
                                1.0,
                              )
                            : (_submitting || progress.busy ? null : 0),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        progress.total != null
                            ? '${progress.completed} of ${progress.total} records'
                            : '${progress.completed} records received',
                        textAlign: TextAlign.center,
                      ),
                      if (!progress.busy) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Retrying automatically every '
                          '${hydratingSyncRetryInterval.inSeconds}s while '
                          "this shop's data downloads.",
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        icon: const Icon(Icons.sync),
                        label: const Text('Retry sync'),
                        onPressed: _submitting || progress.busy
                            ? null
                            : () async {
                                setState(() {
                                  _submitting = true;
                                  _syncError = null;
                                });
                                try {
                                  final status = await ref
                                      .read(platformOnboardingGatewayProvider)
                                      .getClientStatus(
                                        baseUrl: credentials.baseUrl,
                                        apiKey: credentials.apiKey,
                                      );
                                  if (status.isOwner) {
                                    // Reconcile an invitation that failed before changing membership.
                                    await ref
                                        .read(syncServiceProvider)
                                        .reconcileFailedInitialJoin();
                                    if (mounted) setState(() {});
                                    return;
                                  }
                                  await ref
                                      .read(licenseServiceProvider)
                                      .confirmJoinedMembership();
                                  await _safeSyncNow();
                                  ref.invalidate(hasAnyUsersProvider);
                                  if (mounted) this.context.go('/');
                                } catch (e) {
                                  if (mounted) {
                                    setState(
                                      () => _syncError = e is PaystackException
                                          ? e.message
                                          : 'Could not verify the shop. Check your connection and retry.',
                                    );
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _submitting = false);
                                  }
                                }
                              },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _resolveChange(PaystackCredentials credentials) async {
    final approval = await requestSensitiveApproval(
      context,
      action: 'Resolve shop change',
    );
    if (approval == null) return;
    try {
      final changed = await ref
          .read(shopSafetyProvider)
          .resolveChange(approval, credentials);
      if (changed) {
        await _afterShopChange();
      } else if (mounted) {
        setState(() {});
      }
    } catch (e) {
      _showMessage(e.toString());
    }
  }
}

/// The email for "Sign in on new devices" (2.1.28). Owns its text controller, so it lives as long as the dialog does
/// (including its closing animation).
class _SigninEmailDialog extends StatefulWidget {
  const _SigninEmailDialog({required this.initial});

  final String initial;

  @override
  State<_SigninEmailDialog> createState() => _SigninEmailDialogState();
}

class _SigninEmailDialogState extends State<_SigninEmailDialog> {
  late final TextEditingController _email = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Sign in on new devices'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'The email to sign in with on a new device. With it you will use the code from the authenticator '
            'you use on this device - after your password, you are asked for it now.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('signin-setup-email'),
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('signin-setup-continue'),
          onPressed: () => Navigator.of(context).pop(_email.text.trim()),
          child: const Text('Continue'),
        ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'core/glass_theme.dart';
import 'core/providers.dart';
import 'core/cart_shortcuts.dart';
import 'core/keyboard_back.dart';
import 'core/utils/monotonic_clock.dart';
import 'domain/services/session_service.dart';
import 'domain/services/theme_settings.dart';
import 'domain/services/sync_service.dart';
import 'domain/services/lan_sync_service.dart';
import 'domain/services/wifi_till_listener.dart';
import 'domain/services/wifi_till_reporter.dart';
import 'domain/services/license_service.dart';
import 'domain/services/clock_health_service.dart';
import 'domain/entities/user_role.dart';
import 'domain/repositories/user_repository.dart';
import 'data/repositories/user_repository_impl.dart';
import 'features/licensing/activation_screen.dart';
import 'features/auth/setup_screen.dart';
import 'features/auth/login_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/users/users_screen.dart';
import 'features/support/support_screen.dart';
import 'features/categories/categories_screen.dart';
import 'features/products/products_screen.dart';
import 'features/checkout/cart_notifier.dart';
import 'features/checkout/held_sales_notifier.dart';
import 'features/checkout/cart_screen.dart';
import 'features/checkout/receipt_screen.dart';
import 'features/checkout/refund_screen.dart';
import 'features/checkout/pending_sales_screen.dart';
import 'domain/services/pending_sales_notifier.dart';
import 'features/settings/payment_settings_screen.dart'
    show currentPaymentCredentialsProvider, PaymentSettingsScreen;
import 'features/settings/business_settings_screen.dart';
import 'features/settings/chemist_settings_screen.dart';
import 'features/settings/shop_sections_screen.dart';
import 'features/products/expiring_soon_screen.dart';
import 'features/reports/prescription_register_screen.dart';
import 'features/settings/device_management_screen.dart'
    show ConnectedDevicesEntryScreen;
import 'features/settings/device_sync_screen.dart';
import 'features/settings/license_screen.dart';
import 'features/settings/region_time_screen.dart';
import 'features/settings/sms_forwarding_screen.dart';
import 'features/settings/till_phone_screen.dart';
import 'features/settings/settings_menu_screen.dart';
import 'features/settings/update_screen.dart';
import 'features/expenses/expenses_screen.dart';
import 'features/reports/reports_screen.dart';
import 'domain/services/update_service.dart';
import 'domain/services/automatic_backup_service.dart';
import 'domain/services/app_lock_settings.dart';
import 'features/settings/privacy_settings_screen.dart';
import 'features/settings/backup_screen.dart';
import 'domain/services/google_drive_backup_service.dart';

part 'app.g.dart';

@riverpod
Future<bool> hasAnyUsers(Ref ref) {
  final UserRepository repo = ref.watch(userRepositoryProvider);
  return repo.hasAnyUsers();
}

/// Bridges Riverpod's reactive session state into go_router's
/// Listenable-based refresh mechanism, so a login/logout re-runs
/// [_redirect] without needing a manual navigation call anywhere.
class _RouterRefreshNotifier extends ChangeNotifier {
  _RouterRefreshNotifier(Ref ref) {
    ref.listen(sessionProvider, (_, _) => notifyListeners());
    ref.listen(licenseChangeSignalProvider, (_, _) => notifyListeners());
  }
}

/// Mirrors PHP's Auth::requireLogin()/requireRole() per-route
/// whitelist: this is the single choke point for "who can see what",
/// the same check [SessionNotifier.can] exposes to use cases.
///
/// Never lets an exception escape - go_router awaits this on every
/// route change, starting with the very first one before anything has
/// painted yet. An unhandled throw here (confirmed possible on iOS
/// Safari specifically: the web database connection can fail to open -
/// see database_connection_web.dart's fallback chain - and every branch
/// below reads through it) left the whole app silently blank with no
/// error a user could ever see, not just this one navigation failing.
/// Staying on the current location is the least presumptuous fallback:
/// unlike guessing '/activate', it doesn't risk telling an already
/// licensed, already logged-in user their setup is missing just because
/// one read glitched.
Future<String?> _redirect(Ref ref, String location) async {
  try {
    return await _redirectOrThrow(ref, location);
  } catch (error, stack) {
    debugPrint('Redirect check failed, staying at $location: $error\n$stack');
    return null;
  }
}

Future<String?> _redirectOrThrow(Ref ref, String location) async {
  final hasLicense = await ref.read(hasCachedLicenseProvider.future);
  if (!hasLicense) {
    // A phone that only passes the till's M-Pesa messages on needs no shop of its own (it uses the till phone's key).
    return location == '/activate' || location == '/join-shop' || location == '/sms-forwarding'
        ? null
        : '/activate';
  }
  if (location == '/join-shop') return null;
  if (location == '/activate') {
    return '/';
  }

  // Registration is started in the background after paid activation so
  // first-time account setup is never held behind a network round trip.
  // Joined-only devices are different: their hydration marker keeps them
  // on the join screen until the invited shop users and settings arrive.
  final credentials = await ref.read(currentPaymentCredentialsProvider.future);
  final hasUsers = await ref.read(hasAnyUsersProvider.future);
  if (credentials.isConfigured &&
      await ref.read(syncServiceProvider).needsInitialPull) {
    return '/join-shop';
  }
  final user = ref.read(sessionProvider);
  final loggedIn = user != null;

  if (!hasUsers) {
    return location == '/setup' ? null : '/setup';
  }
  if (location == '/setup') {
    return loggedIn ? '/' : '/login';
  }
  if (!loggedIn) {
    return location == '/login' ? null : '/login';
  }
  if (await ref.read(syncServiceProvider).hasPendingShopChange) {
    final destination = user.role == UserRole.admin ? '/device-sync' : '/login';
    return location == destination ? null : destination;
  }
  if (location == '/login') {
    return '/';
  }
  if (location == '/users' && user.role != UserRole.admin) {
    return '/';
  }
  // Reports are the shop's money: not for a cashier at all (the owner, 2026-11-23: "I want the reports section
  // completely removed from cashier user"). See canSeeShopFigures.
  if ((location == '/reports' || location == '/prescription-register') && !canSeeShopFigures(user.role)) {
    return '/';
  }
  const inventoryRoles = {UserRole.admin, UserRole.manager};
  if ((location == '/categories' ||
          location == '/products' ||
          location == '/expenses' ||
          location.startsWith('/refund/')) &&
      !inventoryRoles.contains(user.role)) {
    return '/';
  }
  if ((location == '/payment-settings' ||
          location == '/business-settings' ||
          location == '/chemist-settings' ||
          location == '/shop-sections' ||
          location == '/device-sync' ||
          location == '/connected-devices' ||
          location == '/region-time' ||
          location == '/backup') &&
      user.role != UserRole.admin) {
    return '/';
  }
  return null;
}

@Riverpod(keepAlive: true)
GoRouter router(Ref ref) {
  return GoRouter(
    initialLocation: '/',
    refreshListenable: _RouterRefreshNotifier(ref),
    redirect: (context, state) => _redirect(ref, state.matchedLocation),
    routes: [
      GoRoute(
        path: '/activate',
        builder: (context, state) => const ActivationScreen(),
      ),
      GoRoute(
        path: '/join-shop',
        builder: (context, state) => const DeviceSyncScreen(joinOnly: true),
      ),
      GoRoute(path: '/setup', builder: (context, state) => const SetupScreen()),
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      GoRoute(path: '/', builder: (context, state) => const DashboardScreen()),
      GoRoute(path: '/users', builder: (context, state) => const UsersScreen()),
      GoRoute(
        path: '/support',
        builder: (context, state) => SupportScreen(
          initialTicketId: int.tryParse(
            state.uri.queryParameters['ticket'] ?? '',
          ),
        ),
      ),
      GoRoute(
        path: '/categories',
        builder: (context, state) => const CategoriesScreen(),
      ),
      GoRoute(
        path: '/products',
        builder: (context, state) => ProductsScreen(
          lowStockOnly: state.uri.queryParameters['lowStockOnly'] == 'true',
        ),
      ),
      // New Sale opens the sale screen itself (2.1.2: the items and the cart are on one screen). The old address is kept
      // for anything that still asks for it.
      GoRoute(
        path: '/new-sale',
        redirect: (context, state) => '/checkout/cart',
      ),
      GoRoute(
        path: '/checkout/cart',
        builder: (context, state) => const CartScreen(),
      ),
      GoRoute(
        path: '/receipt/:saleId',
        builder: (context, state) => ReceiptScreen(
          saleId: state.pathParameters['saleId']!,
          returnPath: state.uri.queryParameters['from'] == 'reports'
              ? '/reports'
              : '/',
        ),
      ),
      GoRoute(
        path: '/refund/:saleId',
        builder: (context, state) =>
            RefundScreen(saleId: state.pathParameters['saleId']!),
      ),
      GoRoute(
        path: '/payment-settings',
        builder: (context, state) => const PaymentSettingsScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsMenuScreen(),
      ),
      GoRoute(
        path: '/till-phone',
        builder: (context, state) => const TillPhoneScreen(),
      ),
      GoRoute(
        // An Android phone passing the till's payment messages on; extra: a key to fill in.
        path: '/sms-forwarding',
        builder: (context, state) => SmsForwardingScreen(initialKey: state.extra is String ? state.extra as String : null),
      ),
      GoRoute(
        path: '/business-settings',
        builder: (context, state) => const BusinessSettingsScreen(),
      ),
      GoRoute(
        path: '/chemist-settings',
        builder: (context, state) => const ChemistSettingsScreen(),
      ),
      GoRoute(
        path: '/shop-sections',
        builder: (context, state) => const ShopSectionsScreen(),
      ),
      GoRoute(
        path: '/expiring-soon',
        builder: (context, state) => const ExpiringSoonScreen(),
      ),
      GoRoute(
        path: '/prescription-register',
        builder: (context, state) => const PrescriptionRegisterScreen(),
      ),
      GoRoute(
        path: '/device-sync',
        builder: (context, state) => const DeviceSyncScreen(),
      ),
      GoRoute(
        path: '/connected-devices',
        builder: (context, state) => const ConnectedDevicesEntryScreen(),
      ),
      GoRoute(
        path: '/license',
        builder: (context, state) => const LicenseScreen(),
      ),
      GoRoute(
        path: '/region-time',
        builder: (context, state) => const RegionTimeScreen(),
      ),
      GoRoute(
        path: '/update',
        builder: (context, state) => const UpdateScreen(),
      ),
      GoRoute(
        path: '/privacy-settings',
        builder: (context, state) => const PrivacySettingsScreen(),
      ),
      GoRoute(
        path: '/backup',
        builder: (context, state) => const BackupScreen(),
      ),
      GoRoute(
        path: '/expenses',
        builder: (context, state) => const ExpensesScreen(),
      ),
      GoRoute(
        path: '/reports',
        builder: (context, state) => const ReportsScreen(),
      ),
      GoRoute(
        path: '/pending-sales',
        builder: (context, state) => const PendingSalesScreen(),
      ),
    ],
  );
}

const _syncInterval = Duration(seconds: 15);
const _maintenanceInterval = Duration(minutes: 2);

// How often this device tells the others on its network what it holds, so a
// sale made on one till shows up on the rest within a couple of seconds. Its own
// timer, deliberately NOT part of the cloud sync cycle above: that cycle first
// waits on internet requests, and with no internet (a shop working on its LAN
// alone) it can spend a minute doing so before it gets round to the LAN.
const _lanInterval = Duration(seconds: 2);

// How often an online payment that is still unpaid is asked about, wherever in
// the app the cashier happens to be (see _recheckPendingPayments). Cheap when
// there is nothing pending: the timer then does nothing at all.
const _pendingPaymentsInterval = Duration(seconds: 10);

// How often the device that receives the till phone's messages over the Wi-Fi
// tells the shop server about codes used while the server could not be asked
// (see WifiTillReporter). Cheap when there is nothing to tell.
const _wifiTillReportInterval = Duration(seconds: 20);

// How long a "this device may take part in LAN sync" answer is kept before it is
// worked out again (licence checks read secure storage - not every 2 seconds).
const _lanAccessRecheck = Duration(seconds: 30);
// A shared shop terminal left logged in indefinitely is a real handoff
// risk (one cashier's actions attributed to another, or anyone walking
// up gets a logged-in admin session) - checked on its own, more frequent
// cadence than _syncInterval since a 2-minute-granularity check could
// let this run up to 2 minutes over the real timeout. Deliberately does
// NOT touch CartNotifier (keepAlive, never cleared by logout - see its
// own class doc) - an in-progress sale survives this exactly like it
// survives a manual logout today, so the next person to log in (same
// cashier or not) picks up where the cart was left, not an empty one.
const _inactivityCheckInterval = Duration(seconds: 5);

/// F2 (new sale) and F4 (cart) open the sale screen - the items and the cart are one screen since 2.1.2. With it already
/// open, it is not opened a second time: the open one takes the cursor to its search instead.
void openSaleScreen(GoRouter router) {
  if (!CartShortcuts.reopen()) router.push('/checkout/cart');
}

class NexaPosApp extends ConsumerStatefulWidget {
  const NexaPosApp({super.key});

  @override
  ConsumerState<NexaPosApp> createState() => _NexaPosAppState();
}

/// Runs Phase 2 sync automatically - on app resume and on a periodic
/// timer while open - with no manual "sync now" affordance, matching
/// the same app-resume-triggers-an-immediate-check pattern already used
/// for Paystack payment polling (paystack_waiting_screen.dart). Lives
/// at the app root, not the dashboard, since sync must keep running
/// regardless of which screen happens to be open; SyncService itself
/// already no-ops silently when this device isn't registered/joined to
/// a shop yet, so it's always safe to call. Lightweight cloud/LAN change
/// exchange AND license/membership verification run every 15 seconds -
/// the latter moved here from the slower maintenance cadence after a
/// real report that a revoked device took up to two minutes to actually
/// lock out; update checks and backups stay on the separate two-minute
/// maintenance cadence, since those aren't security-sensitive the same
/// way and don't need to multiply heavier background work.
class _NexaPosAppState extends ConsumerState<NexaPosApp>
    with WidgetsBindingObserver {
  Timer? _syncTimer;
  Timer? _maintenanceTimer;
  Timer? _inactivityTimer;
  Timer? _lanTimer;
  Timer? _pendingPaymentsTimer;
  Timer? _wifiTillReportTimer;
  bool _recheckingPayments = false;
  DateTime? _lastActivity;
  DateTime? _backgroundedAt;
  bool _syncing = false;
  bool _maintaining = false;
  bool _lanTicking = false;
  bool _lanAllowed = false;
  Duration? _lanAccessCheckedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recordActivity();
    _runSync();
    _runMaintenance();
    ref.read(pendingPaystackSalesProvider.notifier).reconcile();
    ref.read(cartProvider.notifier).restore();
    ref.read(heldSalesProvider.notifier).restore();
    _scheduleNextSync();
    _maintenanceTimer = Timer.periodic(
      _maintenanceInterval,
      (_) => _runMaintenance(),
    );
    _inactivityTimer = Timer.periodic(
      _inactivityCheckInterval,
      (_) => _checkInactivity(),
    );
    _lanTimer = Timer.periodic(_lanInterval, (_) => _runLanTick());
    _pendingPaymentsTimer = Timer.periodic(
      _pendingPaymentsInterval,
      (_) => _recheckPendingPayments(),
    );
    // The till phone's messages over the Wi-Fi, when this device was set to
    // receive them (Settings > M-Pesa Till Phone): taken whenever the app is open.
    unawaited(ref.read(wifiTillListenerProvider).startIfEnabled().catchError((_) {}));
    _wifiTillReportTimer = Timer.periodic(
      _wifiTillReportInterval,
      (_) => ref.read(wifiTillReporterProvider).run(),
    );
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _syncTimer?.cancel();
    _maintenanceTimer?.cancel();
    _inactivityTimer?.cancel();
    _lanTimer?.cancel();
    _pendingPaymentsTimer?.cancel();
    _wifiTillReportTimer?.cancel();
    super.dispose();
  }

  /// Keeps asking about online payments that are still unpaid. The waiting
  /// screen does this while it is open, but it can be torn down mid-payment
  /// (the app locked itself while the customer paid on their phone, or the
  /// page was reloaded on the way back from the payment page), and the
  /// dashboard's "pending payment" banner would then sit there until the next
  /// restart. A paid sale is finalised and announced on the dashboard.
  Future<void> _recheckPendingPayments() async {
    if (_recheckingPayments) return;
    if (ref.read(pendingPaystackSalesProvider).isEmpty) return;
    _recheckingPayments = true;
    try {
      await ref.read(pendingPaystackSalesProvider.notifier).reconcile();
    } finally {
      _recheckingPayments = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final backgroundedAt = _backgroundedAt;
      final minutes = ref.read(appLockSettingsProvider);
      if (ref.read(sessionProvider) != null &&
          minutes > 0 &&
          backgroundedAt != null &&
          ref.read(clockProvider).now().difference(backgroundedAt) >=
              Duration(minutes: minutes)) {
        ref.read(sessionProvider.notifier).logout();
      }
      _backgroundedAt = null;
      _recordActivity();
      _runSync();
      _runMaintenance();
      _recheckPendingPayments();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _backgroundedAt = ref.read(clockProvider).now();
      if (ref.read(sessionProvider) != null &&
          ref.read(appLockSettingsProvider) == 0) {
        ref.read(sessionProvider.notifier).logout();
      }
    }
  }

  // A one-shot Timer that reschedules itself (rather than Timer.periodic)
  // so each wait picks the current interval fresh - needsInitialPull can
  // flip from true to false partway through, and the very next wait
  // should reflect that immediately, not on whatever cadence a periodic
  // timer happened to already be running on. While a device is still
  // waiting on its very first shop snapshot, this uses
  // hydratingSyncRetryInterval instead of _syncInterval - a fresh join has
  // real, one-time catching-up to do (see
  // SyncService.pullInitialSnapshot/pullRemoteChanges), and any single
  // attempt that stops early (a transient timeout, the server's own
  // per-request page cap) would otherwise sit idle for up to two full
  // minutes before the next try, even though there's known, immediate work
  // left. Confirmed via real production logs during the browser-POS
  // verification: catch-up happens in ~14s bursts of several thousand
  // records, then nothing until the next periodic tick - this just makes
  // "the next tick" arrive in seconds instead of minutes while that
  // initial backlog is still being worked through.
  void _scheduleNextSync() {
    _syncTimer?.cancel();
    ref.read(syncServiceProvider).needsInitialPull.then((needsPull) {
      if (!mounted) return;
      _syncTimer = Timer(
        needsPull ? hydratingSyncRetryInterval : _syncInterval,
        () {
          _runSync().whenComplete(_scheduleNextSync);
        },
      );
    });
  }

  Future<void> _runSync() async {
    if (_syncing) return;
    _syncing = true;
    try {
      // Runs every sync tick, not just the slower maintenance cadence -
      // real report: revoking a device from Connected Devices (or a
      // license simply expiring) took up to two minutes to actually
      // lock that device back to the activation screen, since this used
      // to only run on the maintenance timer. hasAppAccess() below reads
      // whatever this just refreshed, so a revoke is now noticed within
      // about the same ~15s window sales already sync in.
      await ref.read(licenseServiceProvider).backgroundVerify();
      if (await ref.read(licenseServiceProvider).hasAppAccess()) {
        await Future.wait([
          ref.read(syncServiceProvider).runSyncCycle(),
          ref.read(lanSyncServiceProvider).syncNow(),
        ]);
      } else if (await ref.read(licenseServiceProvider).isJoinedMember ||
          await ref.read(licenseServiceProvider).announcesEndedLicense) {
        // A joined device locked because its shop's license ran out must still
        // be reachable on the shop's network: that is how the shop's main
        // device hands it the renewal, with no internet involved. The same goes
        // the other way: a main device whose own license ended stays there to
        // tell the joined devices so. (Cloud sync stays off - there is nothing to
        // sync while the device is locked.)
        await ref.read(lanSyncServiceProvider).syncNow();
      }
    } finally {
      _syncing = false;
    }
  }

  /// The 2-second LAN heartbeat: announce to the shop's other devices (they pull
  /// only if this one holds something they do not - see LanPullPolicy). Same rule
  /// as the LAN part of _runSync for who may take part: a device with access, or a
  /// joined device that is locked (a renewal reaches it this way with no internet).
  Future<void> _runLanTick() async {
    if (_lanTicking) return;
    _lanTicking = true;
    try {
      final now = ref.read(monotonicClockProvider).elapsed();
      final checkedAt = _lanAccessCheckedAt;
      if (checkedAt == null || now - checkedAt >= _lanAccessRecheck) {
        _lanAccessCheckedAt = now;
        _lanAllowed =
            await ref.read(hasCachedLicenseProvider.future) ||
            await ref.read(licenseServiceProvider).isJoinedMember ||
            await ref.read(licenseServiceProvider).announcesEndedLicense;
      }
      if (_lanAllowed && mounted) {
        await ref.read(lanSyncServiceProvider).syncNow();
      }
    } catch (_) {
      // A missed heartbeat is made up for by the next one.
    } finally {
      _lanTicking = false;
    }
  }

  Future<void> _runMaintenance() async {
    if (_maintaining) return;
    _maintaining = true;
    try {
      await ref.read(updateAvailabilityProvider.notifier).check();
      // Throttled inside (every 30 minutes, sooner after a failed try), so this
      // is cheap on most ticks. Best-effort: a clock check must never get in
      // the way of the update check or the backup that follow it.
      try {
        await ref.read(clockHealthProvider.notifier).check();
      } catch (_) {}
      if (ref.read(sessionProvider) != null) {
        final newBackup = await ref
            .read(automaticBackupServiceProvider)
            .runIfDue();
        if (newBackup != null) {
          // Best-effort mirror: a flaky Drive connection must not break the
          // sync cycle that runs this. The local backup above already
          // succeeded regardless of what happens here.
          try {
            await ref
                .read(googleDriveBackupServiceProvider)
                .uploadLatestBackupIfConnected();
          } catch (_) {}
        }
      }
    } finally {
      _maintaining = false;
    }
  }

  // Observes without consuming - returning false lets every key event
  // continue on to whatever field/shortcut normally handles it, exactly
  // as if this listener weren't here at all.
  bool _onKeyEvent(KeyEvent event) {
    _recordActivity();
    return false;
  }

  void _recordActivity([PointerEvent? _]) =>
      _lastActivity = ref.read(clockProvider).now();

  void _checkInactivity() {
    if (ref.read(sessionProvider) == null) return;
    final lastActivity = _lastActivity;
    if (lastActivity == null) return;
    final minutes = ref.read(appLockSettingsProvider);
    // 0 locks on leaving the app (didChangeAppLifecycleState), appLockNever
    // not at all: neither has an idle timer.
    if (minutes <= 0) return;
    if (ref.read(clockProvider).now().difference(lastActivity) >=
        Duration(minutes: minutes)) {
      ref.read(sessionProvider.notifier).logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(themeSettingsProvider);
    return Listener(
      onPointerDown: _recordActivity,
      onPointerSignal: _recordActivity,
      behavior: HitTestBehavior.translucent,
      child: MaterialApp.router(
        title: 'NexaPOS',
        // The glass look (2026-12-19): same indigo colours, frosted surfaces - see core/glass_theme.dart.
        theme: GlassTheme.light(),
        darkTheme: GlassTheme.dark(),
        themeMode: themeMode,
        routerConfig: router,
        builder: (context, child) => CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                keyboardBack(router),
            const SingleActivator(LogicalKeyboardKey.f2): () =>
                openSaleScreen(router),
            const SingleActivator(LogicalKeyboardKey.f4): () =>
                openSaleScreen(router),
            const SingleActivator(LogicalKeyboardKey.home, alt: true): () =>
                router.go('/'),
            const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
              keyboardBack(router);
            },
            ...CartShortcuts.bindings,
            const SingleActivator(LogicalKeyboardKey.f1): () {
              final navigatorContext =
                  router.routerDelegate.navigatorKey.currentContext;
              if (navigatorContext == null) return;
              showDialog<void>(
                context: navigatorContext,
                builder: (context) => AlertDialog(
                  title: const Text('Keyboard controls'),
                  content: const Text(
                    'Tab / Shift+Tab: next / previous control\nEnter or Space: activate a button\nArrow keys: choose menu options\nEsc: close a dialog or go back\nF2 or F4: new sale (the items and the cart)\nAlt+Home: dashboard\nAlt+Left: back\nIn the cart:\nF8: switch the payment method (Cash, M-Pesa, Pochi/Buy Goods/Paybill)\nF9 or Ctrl+Enter: complete the sale / send the M-Pesa prompt\nF1: this help',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              );
            },
          },
          // The glass background is painted here, once, behind every screen: go_router builds its pages without the
          // theme's page transitions, so a background added there was never drawn and the see-through screens showed
          // the window's black (owner's screenshots, 2026-12-19).
          child: GlassBackground(
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}

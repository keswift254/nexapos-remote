import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/payments/platform_http_client.dart';
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../domain/entities/paystack_credentials.dart';
import '../../domain/entities/user_role.dart';
import '../../domain/services/paystack_credentials_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/shop_signin_service.dart';

/// Setting the shop's email for "Sign in on new devices" (2.1.30, owner 2027-01-02: "other users that don't already
/// have setup an email will be notified to enter the email on their dashboard after running the update and a code is
/// sent to the email to confirm it works"). Used by the dashboard card and by Sync & Invites.

/// Words for a failure, for a person.
String shopSigninProblem(Object error) {
  if (error is PaystackOfflineException) {
    return error.timedOut
        ? 'The shop server did not answer in time. Check the connection and try again.'
        : 'Could not reach the shop server. Check this device\'s connection and try again.';
  }
  if (error is PaystackException) return error.message;
  if (error is StateError) return error.message;
  return '$error';
}

/// The two steps in one dialog: the email with the administrator's password (and authenticator code when they have one
/// here), then the code emailed there. Returns the new status, or null when cancelled.
Future<ShopSigninStatus?> showShopSigninEmailSetup(
  BuildContext context, {
  String initialEmail = '',
  PaystackCredentials? credentials,
}) => showDialog<ShopSigninStatus>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _EmailSetupDialog(initialEmail: initialEmail, credentials: credentials),
);

class _EmailSetupDialog extends ConsumerStatefulWidget {
  const _EmailSetupDialog({required this.initialEmail, this.credentials});
  final String initialEmail;
  final PaystackCredentials? credentials;

  @override
  ConsumerState<_EmailSetupDialog> createState() => _EmailSetupDialogState();
}

class _EmailSetupDialogState extends ConsumerState<_EmailSetupDialog> {
  late final _email = TextEditingController(text: widget.initialEmail);
  final _password = TextEditingController();
  final _authenticator = TextEditingController();
  final _code = TextEditingController();
  bool? _hasAuthenticator;
  ShopSigninPendingEmail? _pending;
  bool _busy = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(shopSigninServiceProvider).hasAuthenticator().then((has) {
      if (mounted) setState(() => _hasAuthenticator = has);
    }, onError: (_) {
      if (mounted) setState(() => _hasAuthenticator = false);
    }));
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _authenticator.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final email = _email.text.trim();
    if (!shopSigninEmailOk(email)) return setState(() => _problem = 'Enter a valid email address.');
    if (_password.text.isEmpty) return setState(() => _problem = 'Enter your password.');
    if (_hasAuthenticator == true && !RegExp(r'^\d{6}$').hasMatch(_authenticator.text.replaceAll(RegExp(r'\s'), ''))) {
      return setState(() => _problem = 'Enter the 6-digit code from your authenticator app.');
    }
    await _run(() async {
      final pending = await ref.read(shopSigninServiceProvider).startEmail(
        email: email,
        password: _password.text,
        authenticatorCode: _hasAuthenticator == true ? _authenticator.text : null,
        credentials: widget.credentials,
      );
      if (!mounted) return;
      setState(() {
        _pending = pending;
        _password.clear();
        _authenticator.clear();
      });
    });
  }

  Future<void> _resend() async {
    final pending = _pending;
    if (pending == null) return;
    await _run(() async {
      final again = await ref.read(shopSigninServiceProvider).resendEmail(pending, credentials: widget.credentials);
      if (!mounted) return;
      setState(() => _pending = again);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('A new code was sent to ${again.email}.')));
    });
  }

  Future<void> _confirm() async {
    final pending = _pending;
    if (pending == null) return;
    await _run(() async {
      final status = await ref.read(shopSigninServiceProvider).confirmEmail(pending, _code.text, credentials: widget.credentials);
      if (mounted) Navigator.of(context).pop(status);
    });
  }

  Future<void> _run(Future<void> Function() step) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await step();
    } catch (e) {
      if (mounted) setState(() => _problem = shopSigninProblem(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = _pending;
    final problem = _problem;
    return AlertDialog(
      title: const Text('The shop\'s email for signing in'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pending == null) ...[
                Text(
                  'A new phone or PC signs in to this shop with this email: NexaPOS emails a code there, and the new '
                  'device can then take over as the main device. Use an email only the owner reads.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('signin-setup-email'),
                  controller: _email,
                  autofocus: widget.initialEmail.isEmpty,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('signin-setup-password'),
                  controller: _password,
                  obscureText: true,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Your password'),
                  onSubmitted: (_) => _hasAuthenticator == true || _busy ? null : _send(),
                ),
                if (_hasAuthenticator == true) ...[
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('signin-setup-authenticator'),
                    controller: _authenticator,
                    keyboardType: TextInputType.number,
                    maxLength: 7,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: 'Authenticator code', counterText: ''),
                    onSubmitted: (_) => _busy ? null : _send(),
                  ),
                  Text(
                    'Your authenticator will be needed too when a new device signs in.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ] else ...[
                Text(
                  'We sent a 6-digit code to ${pending.email}. Enter it here (it works for ${pending.minutes} minutes). '
                  'Check the spam folder if it is not in the inbox.',
                  key: const Key('signin-setup-sent'),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('signin-setup-code'),
                  controller: _code,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  maxLength: 7,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Code from the email', counterText: ''),
                  onSubmitted: (_) => _busy ? null : _confirm(),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('signin-setup-resend'),
                    onPressed: _busy ? null : _resend,
                    child: const Text('Send the code again'),
                  ),
                ),
              ],
              if (problem != null) ...[
                const SizedBox(height: 8),
                Text(
                  problem,
                  key: const Key('signin-setup-problem'),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          key: const Key('signin-setup-continue'),
          onPressed: _busy || _hasAuthenticator == null ? null : (pending == null ? _send : _confirm),
          child: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(pending == null ? 'Send code' : 'Confirm'),
        ),
      ],
    );
  }
}

/// Asks the signed-in administrator's password again (the shop's server checks it). Null when cancelled.
Future<String?> askShopSigninPassword(BuildContext context, {required String title, required String message}) =>
    showDialog<String>(
      context: context,
      builder: (dialogContext) => _PasswordDialog(title: title, message: message),
    );

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.title, required this.message});
  final String title;
  final String message;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _done() {
    if (_password.text.isEmpty) return;
    Navigator.of(context).pop(_password.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.message, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 12),
        TextField(
          key: const Key('signin-password'),
          controller: _password,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Your password'),
          onSubmitted: (_) => _done(),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      FilledButton(key: const Key('signin-password-ok'), onPressed: _done, child: const Text('Continue')),
    ],
  );
}

/// The dashboard's card on the shop's MAIN device, for an administrator, while the shop has no email for signing in on
/// new devices (after updating to 2.1.30; a shop that paid gets its purchase email without asking). "Later" hides it for
/// a day. Nothing shows on the web, on a till that is not the main device, or when the shop server cannot be reached.
class ShopSigninEmailBanner extends ConsumerStatefulWidget {
  const ShopSigninEmailBanner({super.key});

  @override
  ConsumerState<ShopSigninEmailBanner> createState() => _ShopSigninEmailBannerState();
}

class _ShopSigninEmailBannerState extends ConsumerState<ShopSigninEmailBanner> {
  /// A dashboard can stay open for days at a till: look again now and then.
  static const _lookAgainEvery = Duration(hours: 1);

  ShopSigninStatus? _status;
  PaystackCredentials? _credentials;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_evaluate());
    _timer = Timer.periodic(_lookAgainEvery, (_) => _evaluate());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _evaluate() async {
    ShopSigninStatus? show;
    PaystackCredentials? credentials;
    final user = ref.read(sessionProvider);
    if (!kIsWeb && user != null && user.role == UserRole.admin) {
      try {
        final service = ref.read(shopSigninServiceProvider);
        credentials = await ref.read(paystackCredentialsServiceProvider).load();
        if (credentials.isConfigured && !await service.emailCardPutOff()) {
          // A till that is not the main device is refused (403): no card there.
          final status = await service.status(credentials: credentials).timeout(const Duration(seconds: 20));
          if (status.needsEmail) show = status;
        }
      } catch (_) {
        show = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _status = show;
      _credentials = credentials;
    });
  }

  Future<void> _setUp() async {
    final status = _status;
    if (status == null) return;
    final updated = await showShopSigninEmailSetup(
      context,
      initialEmail: status.suggestedEmail,
      credentials: _credentials,
    );
    if (updated == null || !mounted) return;
    setState(() => _status = null);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Signing in on new devices is on, with ${updated.email}.')),
    );
  }

  Future<void> _later() async {
    setState(() => _status = null);
    try {
      await ref.read(shopSigninServiceProvider).putOffEmailCard();
    } catch (_) {
      // Worst case it shows again next time.
    }
  }

  @override
  Widget build(BuildContext context) {
    // A different person signing in gets their own answer.
    ref.listen(sessionProvider, (_, _) => _evaluate());
    final status = _status;
    if (status == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        key: const Key('shop-signin-email-banner'),
        color: theme.colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.mark_email_read_outlined),
                title: const Text('Set the shop\'s email for signing in'),
                subtitle: Text(
                  status.suggestedEmail.isNotEmpty
                      ? 'Confirm ${status.suggestedEmail} (or another email) with a code we send there. Then a new phone '
                            'or PC can sign in to this shop, and you are never locked out if this device is lost.'
                      : 'Enter an email only the owner reads and confirm it with a code we send there. Then a new phone '
                            'or PC can sign in to this shop, and you are never locked out if this device is lost.',
                ),
              ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    key: const Key('shop-signin-email-later'),
                    onPressed: _later,
                    child: const Text('Later'),
                  ),
                  FilledButton(
                    key: const Key('shop-signin-email-set'),
                    onPressed: _setUp,
                    child: const Text('Set email'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/session_service.dart';
import '../../domain/services/app_security_service.dart';
import 'support_recovery_dialog.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _submitting = false;
  bool _waitingForDeviceAuthentication = false;
  String? _error;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_usernameController.text.trim().toLowerCase() == 'nexapos-support') {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            SupportRecoveryDialog(initialPassword: _passwordController.text),
      );
      _passwordController.clear();
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    final result = await ref
        .read(sessionProvider.notifier)
        .login(_usernameController.text, _passwordController.text);

    result.when(
      ok: (_) {},
      failure: (message) => setState(() {
        _submitting = false;
        _error = message;
      }),
    );
  }

  Future<void> _useDeviceAuthentication() async {
    setState(() {
      _submitting = true;
      _waitingForDeviceAuthentication = true;
      _error = null;
    });
    final result = await ref
        .read(sessionProvider.notifier)
        .loginWithDeviceAuthentication();
    if (!mounted) return;
    setState(() => _waitingForDeviceAuthentication = false);
    result.when(
      ok: (_) {},
      failure: (message) => setState(() {
        _submitting = false;
        _error = message;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The NexaPOS logo (2.1.16, was a plain till icon and the name): on a white rounded tile, since the
                  // logo has a white background and the screen may be dark.
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Image.asset(
                        'assets/branding/nexapos_logo.png',
                        key: const ValueKey('loginLogo'),
                        width: 140,
                        height: 140,
                        semanticLabel: 'NexaPOS',
                        errorBuilder: (_, _, _) => Icon(
                          Icons.point_of_sale,
                          size: 48,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _usernameController,
                    decoration: const InputDecoration(labelText: 'Username'),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Enter your username'
                        : null,
                    onFieldSubmitted: (_) => _submit(),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _passwordController,
                    decoration: const InputDecoration(labelText: 'Password'),
                    obscureText: true,
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'Enter your password' : null,
                    onFieldSubmitted: (_) => _submit(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Sign in'),
                  ),
                  FutureBuilder<bool>(
                    future: ref
                        .read(appSecurityServiceProvider)
                        .canUseBiometricLogin(),
                    builder: (context, snapshot) => snapshot.data == true
                        ? Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: OutlinedButton.icon(
                              onPressed: _submitting
                                  ? null
                                  : _useDeviceAuthentication,
                              icon: const Icon(Icons.fingerprint),
                              label: Text(
                                kIsWeb
                                    ? 'Quick sign in (Face ID or fingerprint)'
                                    : 'Use fingerprint, face, or Windows Hello',
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (_waitingForDeviceAuthentication &&
                      !kIsWeb &&
                      defaultTargetPlatform == TargetPlatform.windows)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        'Waiting for Windows Hello. If its prompt is hidden, '
                        'select the Windows Security icon on the taskbar.',
                        key: Key('windows-hello-taskbar-hint'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  TextButton.icon(
                    onPressed: _submitting
                        ? null
                        : () => showDialog<void>(
                            context: context,
                            barrierDismissible: false,
                            builder: (_) => const SupportRecoveryDialog(),
                          ),
                    icon: const Icon(Icons.lock_reset),
                    label: const Text('Forgot login details?'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

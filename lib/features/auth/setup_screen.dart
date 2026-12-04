import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/entities/user_role.dart';
import '../../domain/region/regions.dart';
import '../../domain/services/auth_service.dart';
import '../../domain/services/clock_health_service.dart';
import '../../domain/services/password_rules.dart';
import '../../domain/services/region_settings_service.dart';
import '../../domain/services/session_service.dart';
import '../region/region_picker.dart';
import 'sign_in_kind_picker.dart';

/// Shown once, on first launch, when no users exist yet. Unlike PHP's
/// install SQL (which seeds a known admin@pos.local/admin123 row), a
/// distributable APK never ships a default credential - this screen is
/// the only way an admin account comes to exist.
class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  // PIN or password: the owner chooses for their own account.
  SignInKind _signInKind = SignInKind.password;
  bool _submitting = false;
  String? _error;

  /// Where the shop is. Starts as a guess from the time zone this device is
  /// already set to (Kenya when nothing matches), which the person confirms or
  /// changes before creating the account.
  late RegionSettings _region = _guessRegion();

  RegionSettings _guessRegion() {
    final guess = suggestRegion(ref.read(deviceUtcOffsetProvider)());
    return RegionSettings(region: guess.region, zone: guess.zone);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_passwordController.text != _confirmController.text) {
      setState(() => _error = _signInKind == SignInKind.pin ? 'The PINs do not match.' : 'Passwords do not match.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final result = await ref.read(authServiceProvider).createUser(
          name: _nameController.text,
          username: _usernameController.text,
          password: _passwordController.text,
          role: UserRole.admin,
          signInKind: _signInKind,
        );

    await result.when(
      ok: (_) async {
        // Best effort, and deliberately not awaited: remembering the region
        // must never delay or block the account being used - it can be set
        // later under Settings > Region and Time.
        unawaited(
          ref
              .read(regionSettingsProvider.notifier)
              .save(_region)
              .catchError((Object _) {}),
        );
        final loginResult = await ref.read(sessionProvider.notifier).login(
              _usernameController.text.trim(),
              _passwordController.text,
            );
        loginResult.when(
          ok: (_) {},
          failure: (message) => setState(() {
            _submitting = false;
            _error = message;
          }),
        );
      },
      failure: (message) async => setState(() {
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
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Set up NexaPOS', style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 8),
                  const Text('Create the first admin account for this device.'),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _nameController,
                    decoration: const InputDecoration(labelText: 'Your name'),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _usernameController,
                    decoration: const InputDecoration(labelText: 'Username'),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter a username' : null,
                  ),
                  const SizedBox(height: 12),
                  SignInKindPicker(
                    value: _signInKind,
                    onChanged: (kind) => setState(() {
                      _signInKind = kind;
                      _passwordController.clear();
                      _confirmController.clear();
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _passwordController,
                    decoration: InputDecoration(
                      labelText: _signInKind == SignInKind.pin ? 'PIN' : 'Password',
                      helperText: signInHelp(_signInKind),
                    ),
                    obscureText: true,
                    keyboardType: signInKeyboard(_signInKind),
                    inputFormatters: signInFormatters(_signInKind),
                    validator: (v) => passwordProblem(v ?? '', kind: _signInKind, username: _usernameController.text),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _confirmController,
                    decoration: InputDecoration(labelText: _signInKind == SignInKind.pin ? 'Confirm PIN' : 'Confirm password'),
                    obscureText: true,
                    keyboardType: signInKeyboard(_signInKind),
                    inputFormatters: signInFormatters(_signInKind),
                  ),
                  const SizedBox(height: 24),
                  Text("Your shop's region", style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 4),
                  const Text(
                    'NexaPOS uses this to check that this device shows your local time.',
                  ),
                  const SizedBox(height: 8),
                  RegionPicker(
                    selected: _region,
                    onChanged: (value) => setState(() => _region = value),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const SizedBox(
                            height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Create admin account'),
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

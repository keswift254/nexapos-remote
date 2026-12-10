import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/entities/user_role.dart';
import '../../domain/services/sensitive_action_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/license_service.dart';
import '../../core/providers.dart';

Future<ActionApproval?> requestSensitiveApproval(
  BuildContext context, {
  required String action,
  bool requireAuthenticator = true,
  Set<UserRole> roles = administratorsOnly,
}) => showDialog<ActionApproval>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _ApprovalDialog(
    action: action,
    requireAuthenticator: requireAuthenticator,
    roles: roles,
  ),
);

class _ApprovalDialog extends ConsumerStatefulWidget {
  final String action;
  final bool requireAuthenticator;
  final Set<UserRole> roles;
  const _ApprovalDialog({
    required this.action,
    this.requireAuthenticator = true,
    this.roles = administratorsOnly,
  });
  @override
  ConsumerState<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends ConsumerState<_ApprovalDialog> {
  final password = TextEditingController();
  final code = TextEditingController();
  String? secret;
  String? error;
  bool verifiedPassword = false;
  bool busy = false;
  String? deviceId;

  @override
  void initState() {
    super.initState();
    ref.read(syncMetadataProvider).deviceId().then((id) {
      if (mounted) setState(() => deviceId = id);
    });
  }

  Future<void> checkReset() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref.read(licenseServiceProvider).checkAuthenticatorReset();
      final service = ref.read(sensitiveActionProvider);
      final id = await service.verifyPassword(
        ref.read(sessionProvider)!.username,
        password.text,
      );
      final enrolled = await service.isEnrolled(id);
      if (mounted) {
        setState(() {
          secret = enrolled ? null : service.newSecret();
          code.clear();
          error = enrolled
              ? 'No new approved reset. Contact support with your device ID.'
              : null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    password.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> verify() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final service = ref.read(sensitiveActionProvider);
      final username = ref.read(sessionProvider)?.username ?? '';
      if (!widget.requireAuthenticator) {
        final approval = await service.approveWithPasswordOnly(
          username: username,
          password: password.text,
          action: widget.action,
          roles: widget.roles,
        );
        if (mounted) Navigator.pop(context, approval);
        return;
      }
      if (!verifiedPassword) {
        final id = await service.verifyPassword(username, password.text);
        final enrolled = await service.isEnrolled(id);
        if (!mounted) return;
        setState(() {
          verifiedPassword = true;
          secret = enrolled ? null : service.newSecret();
        });
      } else {
        final approval = await service.approve(
          username: username,
          password: password.text,
          code: code.text,
          action: widget.action,
          enrollmentSecret: secret,
        );
        if (mounted) Navigator.pop(context, approval);
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.action),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ref.watch(sessionProvider)?.username ?? 'Administrator'),
            TextField(
              controller: password,
              obscureText: true,
              enabled: !busy && !verifiedPassword,
              decoration: InputDecoration(
                labelText: widget.roles == administratorsOnly
                    ? 'Administrator password'
                    : 'Your password',
              ),
              onSubmitted: (_) => busy ? null : verify(),
            ),
            if (verifiedPassword) ...[
              const SizedBox(height: 16),
              if (secret != null) ...[
                const Text(
                  'Add NexaPOS to your authenticator using this setup key. Keep a secure copy for recovery.',
                ),
                const SizedBox(height: 8),
                Center(
                  child: QrImageView(
                    data: _otpUri(
                      secret!,
                      ref.read(sessionProvider)?.username ?? 'admin',
                    ),
                    size: 180,
                    backgroundColor: Colors.white,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        groupedAuthenticatorKey(secret!),
                        key: const Key('authenticator-setup-key'),
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 16, letterSpacing: 1),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy setup key',
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: secret!));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Setup key copied.')),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_outlined),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              const Text('Authenticator code'),
              const SizedBox(height: 8),
              _OtpCodeField(
                controller: code,
                enabled: !busy,
                onSubmitted: () => busy ? null : verify(),
              ),
            ],
            if (verifiedPassword)
              TextButton.icon(
                onPressed: busy ? null : () => _showRecoveryHelp(context),
                icon: const Icon(Icons.help_outline),
                label: const Text('Lost access to your authenticator?'),
              ),
            if (verifiedPassword) ...[
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      'Device ID: ${deviceId ?? "Loading..."}',
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy device ID',
                    icon: const Icon(Icons.copy),
                    onPressed: deviceId == null
                        ? null
                        : () =>
                              Clipboard.setData(ClipboardData(text: deviceId!)),
                  ),
                ],
              ),
              TextButton.icon(
                onPressed: busy ? null : checkReset,
                icon: const Icon(Icons.refresh),
                label: const Text('Check for approved reset'),
              ),
            ],
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : verify,
        child: Text(
          busy
              ? 'Verifying...'
              : verifiedPassword
              ? 'Authorize'
              : 'Continue',
        ),
      ),
    ],
  );

  String _otpUri(String secret, String username) {
    final label = Uri.encodeComponent('NexaPOS:$username');
    final issuer = Uri.encodeComponent('NexaPOS');
    return 'otpauth://totp/$label?secret=$secret&issuer=$issuer&algorithm=SHA1&digits=6&period=30';
  }

  Future<void> _showRecoveryHelp(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Authenticator recovery'),
      content: const Text(
        'Use the saved setup key to add NexaPOS to a new authenticator. '
        'If the key is unavailable, contact the shop owner or NexaPOS support. '
        'A reset must be approved by an administrator after verifying ownership; '
        'there is no safe password-only bypass.',
      ),
      actions: [
        TextButton.icon(
          onPressed: () => launchUrl(
            Uri.parse('https://wa.me/message/M5SGWZ664XJ4C1'),
            mode: LaunchMode.externalApplication,
          ),
          icon: const Icon(Icons.chat_outlined),
          label: const Text('Contact support'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// Six single-digit boxes that keep [controller]'s text as the joined
/// 6-digit string, so callers (verify()'s `code.text`) don't change.
/// Typing a digit auto-advances to the next box; backspace on an already
/// empty box steps back to the previous one; pasting/typing several
/// digits at once (e.g. from an authenticator app's copy button) fills
/// forward from the box it landed in instead of being rejected.
class _OtpCodeField extends StatefulWidget {
  final TextEditingController controller;
  final bool enabled;
  final VoidCallback? onSubmitted;
  const _OtpCodeField({
    required this.controller,
    required this.enabled,
    this.onSubmitted,
  });

  @override
  State<_OtpCodeField> createState() => _OtpCodeFieldState();
}

class _OtpCodeFieldState extends State<_OtpCodeField> {
  static const _length = 6;
  late final List<TextEditingController> _boxes;
  late final List<FocusNode> _focusNodes;

  @override
  void initState() {
    super.initState();
    _boxes = List.generate(_length, (_) => TextEditingController());
    _focusNodes = List.generate(
      _length,
      (i) => FocusNode(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.backspace &&
              _boxes[i].text.isEmpty &&
              i > 0) {
            _boxes[i - 1].clear();
            _updateParent();
            _focusNodes[i - 1].requestFocus();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
      ),
    );
    _syncFromController();
    widget.controller.addListener(_syncFromController);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNodes.first.requestFocus();
    });
  }

  void _syncFromController() {
    final text = widget.controller.text;
    for (var i = 0; i < _length; i++) {
      final ch = i < text.length ? text[i] : '';
      if (_boxes[i].text != ch) _boxes[i].text = ch;
    }
  }

  void _updateParent() {
    widget.controller.text = _boxes.map((c) => c.text).join();
  }

  void _handleChanged(int index, String rawValue) {
    final digits = rawValue.replaceAll(RegExp(r'\D'), '');
    if (digits.length <= 1) {
      if (_boxes[index].text != digits) {
        _boxes[index].text = digits;
        _boxes[index].selection = TextSelection.collapsed(
          offset: digits.length,
        );
      }
      _updateParent();
      if (digits.isNotEmpty) {
        if (index < _length - 1) {
          _focusNodes[index + 1].requestFocus();
        } else {
          widget.onSubmitted?.call();
        }
      }
      return;
    }
    // Several digits arrived at once (paste, or typed too fast to land in
    // separate boxes) - fill forward starting at this box.
    for (var i = 0; i < _length; i++) {
      final srcIndex = i - index;
      if (srcIndex >= 0 && srcIndex < digits.length) {
        _boxes[i].text = digits[srcIndex];
      }
    }
    _updateParent();
    final nextEmpty = _boxes.indexWhere((c) => c.text.isEmpty);
    final target = nextEmpty == -1 ? _length - 1 : nextEmpty;
    _focusNodes[target].requestFocus();
    if (nextEmpty == -1) widget.onSubmitted?.call();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    for (final c in _boxes) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: List.generate(_length, (index) {
      return SizedBox(
        width: 44,
        height: 56,
        child: TextField(
          controller: _boxes[index],
          focusNode: _focusNodes[index],
          enabled: widget.enabled,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textInputAction: index == _length - 1
              ? TextInputAction.done
              : TextInputAction.next,
          decoration: const InputDecoration(
            counterText: '',
            contentPadding: EdgeInsets.zero,
            border: OutlineInputBorder(),
          ),
          onChanged: (value) => _handleChanged(index, value),
          onSubmitted: (_) => widget.onSubmitted?.call(),
        ),
      );
    }),
  );
}

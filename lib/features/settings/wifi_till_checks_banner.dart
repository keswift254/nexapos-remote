import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/entities/user_role.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/wifi_till_listener.dart';

/// The dashboard's warning, on the device that receives the till phone's messages over the Wi-Fi, that some of them may be
/// made up (see WifiTillInbox.checks) - nothing at all while none are, and on every other device. The admin can tap it to
/// see them (Settings > M-Pesa Till Phone); anyone else is told to ask the admin.
class WifiTillChecksBanner extends ConsumerStatefulWidget {
  const WifiTillChecksBanner({super.key});

  @override
  ConsumerState<WifiTillChecksBanner> createState() => _WifiTillChecksBannerState();
}

class _WifiTillChecksBannerState extends ConsumerState<WifiTillChecksBanner> {
  late final WifiTillListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = ref.read(wifiTillListenerProvider);
    unawaited(_read());
  }

  /// Reads the inbox once (afterwards it keeps the count up to date itself) - only where it was ever used.
  Future<void> _read() async {
    try {
      if (_listener.supported && await _listener.inboxInUse()) await _listener.inbox.refreshToCheck();
    } catch (_) {
      // Nothing shown; the reporter reads the inbox within seconds anyway.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_listener.supported) return const SizedBox.shrink();
    return ValueListenableBuilder<int>(
      valueListenable: _listener.inbox.toCheck,
      builder: (context, count, _) {
        if (count <= 0) return const SizedBox.shrink();
        final isAdmin = ref.watch(sessionProvider)?.role == UserRole.admin;
        const what = 'They came over the shop\'s Wi-Fi and may be made up.';
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Card(
            key: const Key('wifi-till-checks-banner'),
            color: Theme.of(context).colorScheme.errorContainer,
            child: ListTile(
              leading: const Icon(Icons.report_gmailerrorred),
              title: Text(count == 1 ? '1 M-Pesa payment to check' : '$count M-Pesa payments to check'),
              subtitle: Text(isAdmin ? '$what Tap to see them.' : '$what Ask the shop admin to check them.'),
              onTap: isAdmin ? () => context.push('/till-phone') : null,
            ),
          ),
        );
      },
    );
  }
}

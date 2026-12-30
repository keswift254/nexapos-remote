import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/payments/platform_http_client.dart';
import '../../domain/services/shop_signin_service.dart';
import '../licensing/restore_dialog.dart';

/// "Make this the main device?" - asked on the sign-in screen of a device that signed in to its shop with the shop's
/// email and authenticator code (2.1.28), once its data has arrived, for as long as the one-time grant lasts.
///
/// Yes: this device becomes the shop's main device and the former main device leaves the shop (the owner's choice:
/// it goes back to the payments page and its copy of the data is cleared), then the paid license is moved here with
/// the license restore (a code emailed to the license email). Later: asked again next time. No: never asked again
/// for this sign-in. Returns quietly when there is nothing to ask.
Future<void> offerMainDevice(BuildContext context, WidgetRef ref) async {
  final service = ref.read(shopSigninServiceProvider);
  ShopSigninOffer? offer;
  try {
    offer = await service.pendingOffer();
  } catch (_) {
    return;
  }
  if (offer == null || !context.mounted) return;

  final label = offer.primaryLabel.isEmpty ? 'the current main device' : '"${offer.primaryLabel}"';
  final lastSeen = offer.primaryLastSeen;
  final seen = lastSeen == null
      ? ''
      : ' (last online ${DateFormat('d MMM yyyy, HH:mm').format(lastSeen.toLocal())})';
  final answer = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      key: const Key('main-device-offer'),
      title: const Text('Make this the main device?'),
      content: SingleChildScrollView(
        child: Text(
          'You signed in to this shop with its email and authenticator code, and its data is now on this device.\n\n'
          'If this becomes the main device, $label$seen leaves the shop: it goes back to the payments page and its '
          'copy of the shop\'s data is cleared. Anything on it that has not synced yet is lost - if you still have it, '
          'open it once first so it can sync.\n\n'
          'Next, the paid license moves here too: a code is emailed to the license email.',
        ),
      ),
      actions: [
        TextButton(
          key: const Key('main-device-offer-no'),
          onPressed: () => Navigator.of(dialogContext).pop('no'),
          child: const Text('No'),
        ),
        TextButton(
          key: const Key('main-device-offer-later'),
          onPressed: () => Navigator.of(dialogContext).pop('later'),
          child: const Text('Later'),
        ),
        FilledButton(
          key: const Key('main-device-offer-yes'),
          onPressed: () => Navigator.of(dialogContext).pop('yes'),
          child: const Text('Make this the main device'),
        ),
      ],
    ),
  );
  if (answer == 'no') {
    await service.dropOffer();
    return;
  }
  if (answer != 'yes' || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  List<String> removed;
  try {
    removed = await service.takePrimary(offer);
  } catch (e) {
    final words = e is PaystackOfflineException
        ? 'Could not reach the shop server. Check the connection; you will be asked again.'
        : e is PaystackException
        ? e.message
        : '$e';
    messenger.showSnackBar(SnackBar(content: Text(words)));
    return;
  }
  final gone = removed.where((name) => name.trim().isNotEmpty).map((name) => '"$name"').join(', ');
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        gone.isEmpty
            ? 'This is now the shop\'s main device.'
            : 'This is now the shop\'s main device. $gone left the shop.',
      ),
    ),
  );
  if (!context.mounted) return;
  final moved = await showRestoreDialog(context, initialEmail: offer.email);
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        moved == true
            ? 'The paid license is on this device now.'
            : 'The license was not moved yet. After signing in, open Settings > My License > '
                  'Move paid license to this device.',
      ),
    ),
  );
}

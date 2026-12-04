import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/sync_health_notice.dart';
import '../../domain/services/sync_service.dart';

/// What the Sync & Invites screen should note, if anything. Looked at again every
/// few minutes; any failure to look just means no note.
final syncNoticeProvider = FutureProvider.autoDispose<SyncNotice?>((ref) async {
  final health = await ref.read(syncServiceProvider).health();
  return syncNoticeFor(health, DateTime.now());
});

final quarantineGroupsProvider = FutureProvider.autoDispose<List<QuarantineGroup>>(
  (ref) => ref.read(syncServiceProvider).quarantineGroups(),
);

/// A note on the Sync & Invites screen that this device's data has not reached the
/// cloud for a while, or that the server has not accepted some of it yet.
/// Nothing at all while all is well.
///
/// It used to sit on the dashboard in red. The owner asked for it to go (2026-12-04):
/// a device that was offline for a while uploads by itself once it is back, so the
/// person at the till does not need telling - it is not urgent. It is kept here,
/// calm, for whoever looks at sync on purpose.
class SyncHealthBanner extends ConsumerStatefulWidget {
  const SyncHealthBanner({super.key, this.lookAgainEvery = const Duration(minutes: 10)});

  final Duration lookAgainEvery;

  @override
  ConsumerState<SyncHealthBanner> createState() => _SyncHealthBannerState();
}

class _SyncHealthBannerState extends ConsumerState<SyncHealthBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.lookAgainEvery, (_) {
      if (mounted) ref.invalidate(syncNoticeProvider);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _showDetails(BuildContext context, SyncNotice notice) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(notice.title),
        content: SingleChildScrollView(
          child: Consumer(
            builder: (context, ref, _) {
              final groups = ref.watch(quarantineGroupsProvider).asData?.value ?? const <QuarantineGroup>[];
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(notice.message.replaceAll(' Tap for details.', '')),
                  if (notice.kind == SyncNoticeKind.rowsRefused && groups.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('What the server said:'),
                    const SizedBox(height: 4),
                    for (final group in groups)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('${group.count} x ${group.tableName}: ${group.reason}'),
                      ),
                  ],
                  const SizedBox(height: 12),
                  const Text('Nothing has been deleted. If this is still here after a day, tell NexaPOS support.'),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            key: const Key('sync-health-close'),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notice = ref.watch(syncNoticeProvider).asData?.value;
    if (notice == null) return const SizedBox.shrink();
    final waiting = notice.kind == SyncNoticeKind.notUploading;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        key: const Key('sync-health-banner'),
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: ListTile(
          leading: Icon(waiting ? Icons.cloud_off : Icons.schedule),
          title: Text(notice.title),
          subtitle: Text(notice.message),
          onTap: () => _showDetails(context, notice),
        ),
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'lan_sync_service.dart';

LanSyncService createLanSyncService(Ref ref) => _NoLanSyncService();

class _NoLanSyncService implements LanSyncService {
  @override
  Future<void> syncNow() async {}

  @override
  Future<void> refreshCredentials() async {}

  @override
  WifiTillPeer? get tillPeer => null;

  @override
  Future<Map<String, dynamic>?> askTillInbox(Map<String, dynamic> request) async => null;

  @override
  Future<void> dispose() async {}
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'lan_sync_service_stub.dart'
    if (dart.library.io) 'lan_sync_service_native.dart';

abstract class LanSyncService {
  Future<void> syncNow();

  /// Replaces any cached shop LAN key with the credentials the platform
  /// currently assigns to this device. Call immediately after joining or
  /// switching shops: register_device initially places a new device in a
  /// temporary shop, so retaining that shop's key would make cloud sync work
  /// while every encrypted packet from the newly joined shop is rejected.
  Future<void> refreshCredentials();

  /// Another device of the shop that receives the till phone's M-Pesa messages over the Wi-Fi (see WifiTillListener), as
  /// its last announcement said - null when none was heard lately.
  WifiTillPeer? get tillPeer;

  /// Sends [request] (see WifiTillInbox.handle) to [tillPeer]'s inbox, encrypted with the shop's LAN key, and returns its
  /// answer; null when there is no such device, or it did not answer.
  Future<Map<String, dynamic>?> askTillInbox(Map<String, dynamic> request);

  Future<void> dispose();
}

class WifiTillPeer {
  const WifiTillPeer({required this.deviceId, required this.address, required this.port});
  final String deviceId;
  final String address;
  final int port;
}

final lanSyncServiceProvider = Provider<LanSyncService>((ref) {
  final service = createLanSyncService(ref);
  ref.onDispose(() => service.dispose());
  return service;
});

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'wifi_till_inbox.dart';
import 'wifi_till_listener.dart';

/// The web: a page cannot listen on the network, so this device never receives the till phone's messages itself (its
/// tills still check payments on the shop server).
WifiTillListener createWifiTillListener(FlutterSecureStorage secure) => _NoWifiTillListener();

class _NoWifiTillListener extends WifiTillListener {
  @override
  final WifiTillInbox inbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());

  @override
  bool get supported => false;

  @override
  bool get enabled => false;

  @override
  bool get listening => false;

  @override
  String? get error => null;

  @override
  String? get key => null;

  @override
  List<WifiTillPhoneMessage> get recentMessages => const [];

  @override
  Future<void> startIfEnabled() async {}

  @override
  Future<void> enable() async {}

  @override
  Future<void> disable() async {}

  @override
  Future<void> replaceKey() async {}

  @override
  Future<List<WifiTillAddress>> addresses() async => const [];

  @override
  Future<bool> inboxInUse() async => false;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/secure_storage_provider.dart';
import '../../data/payments/platform_onboarding_gateway.dart';
import '../../data/sync/sync_table_registry.dart';
import 'lan_announce_scheduler.dart';
import 'lan_cursor_cache.dart';
import 'lan_pull_policy.dart';
import 'lan_sync_service.dart';
import 'license_service.dart';
import 'paystack_credentials_service.dart';
import 'sync_service.dart';
import 'wifi_till_listener.dart';

const _discoveryPort = 47824;
const _credentialStorageKey = 'nexapos.lanSync.credentials.v1';
const _protocolAad = 'nexapos-lan-sync-v1';

class _Credentials {
  final int shopId;
  final String deviceId;
  final List<int> secret;

  const _Credentials(this.shopId, this.deviceId, this.secret);
}

LanSyncService createLanSyncService(Ref ref) => NativeLanSyncService(ref);

class NativeLanSyncService implements LanSyncService {
  final Ref _ref;
  final Cipher _cipher = AesGcm.with256bits();
  RawDatagramSocket? _udp;
  ServerSocket? _server;
  StreamSubscription<RawSocketEvent>? _udpSubscription;
  StreamSubscription<Socket>? _serverSubscription;
  _Credentials? _credentials;
  DateTime? _lastCredentialRefresh;
  Future<void>? _inFlight;
  final Set<String> _connecting = {};
  final Set<String> _seenNonces = {};

  // Devices of the shop that said, in their last announcement, that they receive the till phone's M-Pesa messages over
  // the Wi-Fi - and when that was (monotonic).
  final Map<String, ({String address, int port, Duration at})> _tillPeers = {};

  /// An announcement comes every 2 seconds: a device not heard for this long is taken as gone.
  static const _tillPeerFor = Duration(seconds: 15);

  // Announcements go out every couple of seconds (see app.dart), so what a
  // device holds is summarised in each one and peers only pull when it is ahead
  // of them (see LanPullPolicy). The summary is kept until the database changes.
  late final LanCursorCache _cursorCache = LanCursorCache(
    () => _ref.read(syncServiceProvider).lanRevisionCursors(),
  );
  final LanPullPolicy _policy = LanPullPolicy();
  final Stopwatch _monotonic = Stopwatch()..start();
  bool _watchingDatabase = false;

  // Something changed on THIS device: tell the others now, not at the next tick
  // of the 2-second heartbeat.
  late final LanAnnounceScheduler _scheduler = LanAnnounceScheduler(
    _announceFresh,
  );
  StreamSubscription<Set<dynamic>>? _changeSubscription;

  // Which addresses an announcement goes to (see lanBroadcastTargets); the
  // adapters rarely change, so the list is kept for a little while.
  List<InternetAddress>? _targets;
  Duration? _targetsAt;

  /// More sources than this and the summary would push an announcement past what
  /// one UDP packet carries reliably, so it is left out (peers then pull every
  /// time, as they always did).
  static const _maxSummarySources = 12;

  NativeLanSyncService(this._ref);

  @override
  Future<void> syncNow() =>
      _inFlight ??= _syncNow().whenComplete(() => _inFlight = null);

  @override
  Future<void> refreshCredentials() async {
    // A never-before-seen device is registered into a temporary one-device
    // shop before join_shop moves it into the invited shop. LAN credentials
    // can already have been cached during that window. Cloud requests are not
    // affected (the server resolves the API key's current shop), but LAN
    // envelopes are encrypted with this cached shop id/key and therefore
    // become undecryptable by the real shop. Drop the old credential
    // deliberately; using no LAN key until this online refresh succeeds is
    // safer than continuing to announce as the wrong shop.
    _credentials = null;
    _lastCredentialRefresh = DateTime.now();
    _seenNonces.clear();
    await _ref
        .read(secureStorageProvider)
        .delete(key: _credentialStorageKey);
    await _refreshCredentials();
    // Announce immediately with the replacement key so peers do not have to
    // wait for the next two-second heartbeat after a join/switch.
    if (_credentials != null) {
      await syncNow();
    }
  }

  /// An announcement that is certain to include the newest change: one already
  /// being built may have been assembled before it, so wait for that one and send
  /// another.
  Future<void> _announceFresh() async {
    final building = _inFlight;
    if (building != null) {
      try {
        await building;
      } catch (_) {}
    }
    await syncNow();
  }

  Future<List<InternetAddress>> _broadcastTargets() async {
    final now = _monotonic.elapsed;
    final cached = _targets;
    final at = _targetsAt;
    if (cached != null && at != null && now - at < const Duration(seconds: 15)) {
      return cached;
    }
    var found = <InternetAddress>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      found = [for (final i in interfaces) ...i.addresses];
    } catch (_) {
      // No list: the limited broadcast alone, as before.
    }
    _targets = lanBroadcastTargets(found);
    _targetsAt = now;
    return _targets!;
  }

  Future<void> _syncNow() async {
    final credentials = await _loadCredentials();
    if (credentials == null) return;
    await _ensureListening();
    final server = _server;
    final udp = _udp;
    if (server == null || udp == null) return;
    Map<String, int>? summary;
    try {
      final held = await _cursorCache.get();
      if (held.length <= _maxSummarySources) summary = held;
    } catch (_) {
      // No summary: peers just pull, as they did before summaries existed.
    }
    final announcement = await _encrypt({
      'type': 'announce',
      'sender': credentials.deviceId,
      'port': server.port,
      'timestamp': DateTime.now().toUtc().millisecondsSinceEpoch,
      'cursors': ?summary,
      if (_ref.read(wifiTillListenerProvider).listening) 'till': true,
    }, credentials);
    final bytes = utf8.encode(jsonEncode(announcement));
    // Out of every network adapter, not just the one the system picks for the
    // limited broadcast. A receiver that hears the same packet twice ignores the
    // copy (its nonce has been seen).
    for (final target in await _broadcastTargets()) {
      try {
        udp.send(bytes, target, _discoveryPort);
      } catch (_) {
        // An adapter that cannot send right now must not stop the others.
      }
    }
  }

  Future<_Credentials?> _loadCredentials() async {
    final now = DateTime.now();
    if (_credentials == null) {
      final raw = await _ref
          .read(secureStorageProvider)
          .read(key: _credentialStorageKey);
      if (raw != null) {
        try {
          final json = jsonDecode(raw) as Map<String, dynamic>;
          final secret = base64Decode(json['secret'] as String);
          if (secret.length == 32) {
            _credentials = _Credentials(
              json['shopId'] as int,
              json['deviceId'] as String,
              secret,
            );
          }
        } catch (_) {}
      }
    }

    if (_lastCredentialRefresh == null ||
        now.difference(_lastCredentialRefresh!) >= const Duration(minutes: 2)) {
      _lastCredentialRefresh = now;
      final refresh = _refreshCredentials();
      // With a key already in hand, never make the announcement wait for the
      // server: offline, that wait can last many seconds and is exactly the
      // case LAN sync exists for.
      if (_credentials == null) {
        await refresh;
      } else {
        unawaited(refresh);
      }
    }
    return _credentials;
  }

  Future<void> _refreshCredentials() async {
    try {
      final platform = await _ref.read(paystackCredentialsServiceProvider).load();
      if (platform.isConfigured) {
        final fresh = await _ref
            .read(platformOnboardingGatewayProvider)
            .getLanSyncCredentials(
              baseUrl: platform.baseUrl,
              apiKey: platform.apiKey,
            );
        final secret = base64Decode(fresh.secret);
        if (fresh.shopId > 0 && fresh.deviceId.isNotEmpty && secret.length == 32) {
          _credentials = _Credentials(fresh.shopId, fresh.deviceId, secret);
          await _ref
              .read(secureStorageProvider)
              .write(
                key: _credentialStorageKey,
                value: jsonEncode({
                  'shopId': fresh.shopId,
                  'deviceId': fresh.deviceId,
                  'secret': fresh.secret,
                }),
              );
        }
      }
    } catch (_) {
      // Offline is the exact case LAN sync exists for; retain the last
      // server-issued key already protected by OS secure storage.
    }
  }

  Future<void> _ensureListening() async {
    if (!_watchingDatabase) {
      _watchingDatabase = true;
      final database = _ref.read(appDatabaseProvider);
      _cursorCache.attach(database.tableUpdates());
      _changeSubscription = database.tableUpdates().listen((updates) {
        if (updates.any((u) => syncTableAdapters.containsKey(u.table))) {
          _scheduler.changed();
        }
      });
    }
    if (_server == null) {
      _server = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        0,
        shared: true,
      );
      _serverSubscription = _server!.listen(_handleConnection);
    }
    if (_udp == null) {
      try {
        _udp = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          _discoveryPort,
          reuseAddress: true,
        );
        _udp!.broadcastEnabled = true;
        _udpSubscription = _udp!.listen(_handleDatagramEvent);
      } catch (_) {
        // A blocked UDP listener must not affect cloud sync or checkout.
        _udp?.close();
        _udp = null;
      }
    }
  }

  void _handleDatagramEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read || _udp == null) return;
    Datagram? datagram;
    while ((datagram = _udp!.receive()) != null) {
      final current = datagram!;
      unawaited(_handleAnnouncement(current));
    }
  }

  Future<void> _handleAnnouncement(Datagram datagram) async {
    final credentials = _credentials;
    if (credentials == null) return;
    try {
      final envelope =
          jsonDecode(utf8.decode(datagram.data)) as Map<String, dynamic>;
      final message = await _decrypt(envelope, credentials);
      if (message['type'] != 'announce' || !_fresh(message['timestamp'])) {
        return;
      }
      final sender = message['sender'] as String? ?? '';
      final port = (message['port'] as num? ?? 0).toInt();
      if (sender.isEmpty ||
          sender == credentials.deviceId ||
          port < 1 ||
          port > 65535) {
        return;
      }
      if (message['till'] == true) {
        _tillPeers[sender] = (address: datagram.address.address, port: port, at: _monotonic.elapsed);
      } else {
        _tillPeers.remove(sender);
      }
      final peer = '${datagram.address.address}:$port:$sender';
      if (!_connecting.add(peer)) return;
      try {
        final announced = _summaryOf(message['cursors']);
        Map<String, int> mine;
        try {
          mine = await _cursorCache.get();
        } catch (_) {
          mine = const {};
        }
        if (!_policy.shouldPull(
          peer: sender,
          announced: announced,
          mine: mine,
          now: _monotonic.elapsed,
        )) {
          return;
        }
        final done = await _pullFromPeer(
          datagram.address,
          port,
          sender,
          credentials,
        );
        if (done) {
          _policy.pulled(
            peer: sender,
            announced: announced,
            now: _monotonic.elapsed,
          );
        }
      } finally {
        _connecting.remove(peer);
      }
    } catch (_) {}
  }

  /// The revision summary an announcement carried, or null when it carried none
  /// (an older version of the app) or it is not what it should be.
  Map<String, int>? _summaryOf(Object? raw) {
    if (raw is! Map) return null;
    final result = <String, int>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! num) return null;
      result[key] = value.toInt();
    }
    return result;
  }

  /// True when the peer answered properly (whether or not it had anything).
  Future<bool> _pullFromPeer(
    InternetAddress address,
    int port,
    String expectedSender,
    _Credentials credentials,
  ) async {
    final socket = await Socket.connect(
      address,
      port,
      timeout: const Duration(seconds: 3),
    );
    try {
      final request = await _encrypt({
        'type': 'pull',
        'sender': credentials.deviceId,
        'timestamp': DateTime.now().toUtc().millisecondsSinceEpoch,
        'known': await _cursorCache.get(),
      }, credentials);
      socket.add(utf8.encode('${jsonEncode(request)}\n'));
      await socket.flush();
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 8));
      final response = await _decrypt(
        jsonDecode(line) as Map<String, dynamic>,
        credentials,
      );
      if (response['type'] != 'changes' ||
          response['sender'] != expectedSender ||
          !_fresh(response['timestamp'])) {
        return false;
      }
      final raw = response['changes'] as List? ?? const [];
      final changes = raw
          .whereType<Map>()
          .map((item) => LanSyncChange.fromJson(item.cast<String, dynamic>()))
          .toList();
      await _ref.read(syncServiceProvider).applyLanChanges(changes);
      // The peer may also be handing over the shop's license time (this
      // device is a joined one and the peer is the main device, or another
      // joined device that already follows it). Never allowed to break sync.
      try {
        final offer = LeaseOffer.fromJson(response['lease']);
        if (offer != null) {
          await _ref.read(licenseServiceProvider).acceptLease(offer);
        }
      } catch (_) {}
      return true;
    } finally {
      await socket.close();
    }
  }

  Future<void> _handleConnection(Socket socket) async {
    final credentials = _credentials;
    if (credentials == null) {
      await socket.close();
      return;
    }
    try {
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 8));
      final request = await _decrypt(
        jsonDecode(line) as Map<String, dynamic>,
        credentials,
      );
      if (!_fresh(request['timestamp'])) return;
      final sender = request['sender'] as String? ?? '';
      if (sender.isEmpty || sender == credentials.deviceId) return;
      if (request['type'] == 'till') {
        await _answerTill(socket, request['request'], credentials);
        return;
      }
      if (request['type'] != 'pull') return;
      final knownRaw =
          (request['known'] as Map?)?.cast<String, dynamic>() ?? const {};
      final known = knownRaw.map(
        (key, value) => MapEntry(key, (value as num).toInt()),
      );
      final changes = await _ref
          .read(syncServiceProvider)
          .exportLanChanges(known);
      LeaseOffer? lease;
      try {
        lease = await _ref.read(licenseServiceProvider).leaseToShare();
      } catch (_) {}
      final response = await _encrypt({
        'type': 'changes',
        'sender': credentials.deviceId,
        'timestamp': DateTime.now().toUtc().millisecondsSinceEpoch,
        'changes': changes.map((change) => change.toJson()).toList(),
        if (lease != null) 'lease': lease.toJson(),
      }, credentials);
      socket.add(utf8.encode('${jsonEncode(response)}\n'));
      await socket.flush();
    } catch (_) {
      // Malformed, unauthenticated and abruptly-disconnected peers are ignored.
    } finally {
      await socket.close();
    }
  }

  /// A till of the shop asking THIS device's Wi-Fi payment inbox (see askTillInbox).
  Future<void> _answerTill(Socket socket, Object? request, _Credentials credentials) async {
    final listener = _ref.read(wifiTillListenerProvider);
    final Map<String, dynamic> answer;
    if (!listener.listening) {
      answer = {
        'ok': false,
        'reason': 'not_listening',
        'message': 'This device no longer receives M-Pesa payments over the Wi-Fi.',
      };
    } else if (request is Map) {
      answer = await listener.inbox.handle(request.cast<String, dynamic>());
    } else {
      answer = {'ok': false, 'reason': 'bad_request', 'message': 'This device does not know that request.'};
    }
    final response = await _encrypt({
      'type': 'till_answer',
      'sender': credentials.deviceId,
      'timestamp': DateTime.now().toUtc().millisecondsSinceEpoch,
      'answer': answer,
    }, credentials);
    socket.add(utf8.encode('${jsonEncode(response)}\n'));
    await socket.flush();
  }

  @override
  WifiTillPeer? get tillPeer {
    final now = _monotonic.elapsed;
    _tillPeers.removeWhere((_, peer) => now - peer.at > _tillPeerFor);
    if (_tillPeers.isEmpty) return null;
    final newest = _tillPeers.entries.reduce((a, b) => a.value.at >= b.value.at ? a : b);
    return WifiTillPeer(deviceId: newest.key, address: newest.value.address, port: newest.value.port);
  }

  @override
  Future<Map<String, dynamic>?> askTillInbox(Map<String, dynamic> request) async {
    final peer = tillPeer;
    if (peer == null) return null;
    try {
      final credentials = _credentials ?? await _loadCredentials();
      if (credentials == null) return null;
      final socket = await Socket.connect(peer.address, peer.port, timeout: const Duration(seconds: 3));
      try {
        final envelope = await _encrypt({
          'type': 'till',
          'sender': credentials.deviceId,
          'timestamp': DateTime.now().toUtc().millisecondsSinceEpoch,
          'request': request,
        }, credentials);
        socket.add(utf8.encode('${jsonEncode(envelope)}\n'));
        await socket.flush();
        final line = await socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 8));
        final response = await _decrypt(jsonDecode(line) as Map<String, dynamic>, credentials);
        if (response['type'] != 'till_answer' || response['sender'] != peer.deviceId || !_fresh(response['timestamp'])) {
          return null;
        }
        final answer = response['answer'];
        return answer is Map ? answer.cast<String, dynamic>() : null;
      } finally {
        await socket.close();
      }
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _encrypt(
    Map<String, dynamic> payload,
    _Credentials credentials,
  ) async {
    final nonce = _cipher.newNonce();
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: SecretKey(credentials.secret),
      nonce: nonce,
      aad: utf8.encode('$_protocolAad|${credentials.shopId}'),
    );
    return {
      'version': 1,
      'shop': credentials.shopId,
      'nonce': base64Encode(box.nonce),
      'ciphertext': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
  }

  Future<Map<String, dynamic>> _decrypt(
    Map<String, dynamic> envelope,
    _Credentials credentials,
  ) async {
    if (envelope['version'] != 1 || envelope['shop'] != credentials.shopId) {
      throw const FormatException('Wrong LAN sync protocol or shop.');
    }
    final nonceText = envelope['nonce'] as String? ?? '';
    if (nonceText.isEmpty || !_seenNonces.add(nonceText)) {
      throw const FormatException('Replayed LAN message.');
    }
    if (_seenNonces.length > 2048) _seenNonces.remove(_seenNonces.first);
    final clear = await _cipher.decrypt(
      SecretBox(
        base64Decode(envelope['ciphertext'] as String),
        nonce: base64Decode(nonceText),
        mac: Mac(base64Decode(envelope['mac'] as String)),
      ),
      secretKey: SecretKey(credentials.secret),
      aad: utf8.encode('$_protocolAad|${credentials.shopId}'),
    );
    return (jsonDecode(utf8.decode(clear)) as Map).cast<String, dynamic>();
  }

  bool _fresh(Object? value) {
    final millis = (value as num?)?.toInt();
    if (millis == null) return false;
    return DateTime.now()
            .toUtc()
            .difference(
              DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
            )
            .abs() <
        const Duration(minutes: 5);
  }

  @override
  Future<void> dispose() async {
    _scheduler.dispose();
    await _changeSubscription?.cancel();
    await _cursorCache.dispose();
    await _udpSubscription?.cancel();
    await _serverSubscription?.cancel();
    _udp?.close();
    await _server?.close();
  }
}

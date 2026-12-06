import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'wifi_till_inbox.dart';
import 'wifi_till_listener.dart';

WifiTillListener createWifiTillListener(FlutterSecureStorage secure) => NativeWifiTillListener(secure: secure);

/// The setting and the key: `{"enabled": bool, "key": "nwk_..."}`.
const _settingsKey = 'nexapos.wifiTill.v1';

/// What a phone looking for this device on the network sends (UDP, to [wifiTillPort]); the answer names the port and the
/// key's public name ([wifiTillKeyId]).
const wifiTillDiscoveryQuestion = 'nexapos-till?';

class NativeWifiTillListener extends WifiTillListener {
  NativeWifiTillListener({
    required FlutterSecureStorage secure,
    Future<Directory> Function()? directory,
    this.port = wifiTillPort,
    DateTime Function()? now,
  })  : _secure = secure, // ignore: prefer_initializing_formals
        _now = now ?? DateTime.now,
        _directory = directory ?? getApplicationSupportDirectory {
    inbox = WifiTillInbox(storage: _FileInboxStorage(_directory), now: _now);
  }

  final FlutterSecureStorage _secure;
  final Future<Directory> Function() _directory;
  final DateTime Function() _now;

  /// The TCP and UDP port listened on ([wifiTillPort]; another in tests).
  final int port;

  @override
  late final WifiTillInbox inbox;

  HttpServer? _server;
  RawDatagramSocket? _udp;
  bool _enabled = false;
  String? _key;
  String? _error;
  bool _settingsRead = false;
  Future<void> _changes = Future.value();
  final List<WifiTillPhoneMessage> _recent = [];

  @override
  bool get supported => true;

  @override
  bool get enabled => _enabled;

  @override
  bool get listening => _server != null;

  @override
  String? get error => _error;

  @override
  String? get key => _key;

  @override
  List<WifiTillPhoneMessage> get recentMessages => List.unmodifiable(_recent);

  /// One change of the setting at a time (a tap on the switch while the app is still starting it, say).
  Future<void> _serial(Future<void> Function() change) {
    final next = _changes.then((_) => change());
    _changes = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<void> _readSettings() async {
    if (_settingsRead) return;
    _settingsRead = true;
    try {
      final raw = await _secure.read(key: _settingsKey);
      if (raw == null) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final key = json['key'];
      _key = key is String && isWifiTillKey(key) ? key : null;
      _enabled = json['enabled'] == true && _key != null;
    } catch (_) {
      // Unreadable: off, as if never set.
    }
  }

  Future<void> _writeSettings() =>
      _secure.write(key: _settingsKey, value: jsonEncode({'enabled': _enabled, 'key': _key}));

  @override
  Future<void> startIfEnabled() => _serial(() async {
        await _readSettings();
        if (_enabled) await _start();
      });

  @override
  Future<void> enable() => _serial(() async {
        await _readSettings();
        _key ??= newWifiTillKey();
        _enabled = true;
        await _writeSettings();
        await _start();
        notifyListeners();
      });

  @override
  Future<void> disable() => _serial(() async {
        await _readSettings();
        _enabled = false;
        await _writeSettings();
        await _stop();
        _error = null;
        notifyListeners();
      });

  @override
  Future<void> replaceKey() => _serial(() async {
        await _readSettings();
        _key = newWifiTillKey();
        await _writeSettings();
        notifyListeners();
      });

  Future<void> _start() async {
    if (_server == null) {
      try {
        final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
        server.idleTimeout = const Duration(seconds: 20);
        server.listen((request) => unawaited(_answer(request)), onError: (_) {});
        _server = server;
        _error = null;
      } on SocketException {
        _error = 'This device cannot receive on port $port: another program (or NexaPOS opened twice) is using it. '
            'Close it, or restart this device, then turn this on again.';
      }
    }
    if (_server != null && _udp == null) {
      try {
        final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true);
        udp.listen((event) {
          if (event == RawSocketEvent.read) _answerDiscovery(udp);
        }, onError: (_) {});
        _udp = udp;
      } catch (_) {
        // Without it a phone cannot FIND this device when its address changes; the address it has still works.
      }
    }
    notifyListeners();
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    _udp?.close();
    _udp = null;
    await server?.close(force: true);
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    try {
      final key = _key;
      if (key == null || !_enabled) {
        response.statusCode = 503;
        await response.close();
        return;
      }
      final body = BytesBuilder(copy: false);
      var tooLong = false;
      await for (final chunk in request.timeout(const Duration(seconds: 10))) {
        if (body.length + chunk.length > wifiTillMaxBody) {
          tooLong = true;
          break;
        }
        body.add(chunk);
      }
      final answer = await answerTillPhone(
        key: key,
        inbox: inbox,
        method: request.method,
        path: request.uri.path,
        // Over the limit: one byte more than allowed is enough for the answer to say so.
        body: tooLong ? Uint8List(wifiTillMaxBody + 1) : body.takeBytes(),
        now: _now().toUtc(),
        remoteAddress: request.connectionInfo?.remoteAddress.address,
        // [] not value(): value() throws when a header comes twice.
        userAgent: request.headers[HttpHeaders.userAgentHeader]?.first,
      );
      // With its length given (not sent in chunks): the Android app reads the answer off a plain socket.
      final bytes = utf8.encode(answer.body);
      response
        ..statusCode = answer.status
        ..headers.set(HttpHeaders.contentTypeHeader, answer.contentType)
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..contentLength = bytes.length
        ..add(bytes);
      await response.close();
      final message = answer.message;
      if (message != null) {
        _recent.insert(0, message);
        if (_recent.length > 20) _recent.removeLast();
        notifyListeners();
      }
    } catch (_) {
      // A phone that went away mid-request, or a request too slow: nothing to answer.
      try {
        await response.close();
      } catch (_) {}
    }
  }

  void _answerDiscovery(RawDatagramSocket udp) {
    Datagram? datagram;
    while ((datagram = udp.receive()) != null) {
      final asked = datagram!;
      final key = _key;
      if (key == null || !_enabled || _server == null) continue;
      if (asked.data.length > 64 || utf8.decode(asked.data, allowMalformed: true).trim() != wifiTillDiscoveryQuestion) {
        continue;
      }
      try {
        udp.send(
          utf8.encode(jsonEncode({'nexapos': 'till', 'port': port, 'kid': wifiTillKeyId(key)})),
          asked.address,
          asked.port,
        );
      } catch (_) {}
    }
  }

  @override
  Future<List<WifiTillAddress>> addresses() async {
    final found = <WifiTillAddress>[];
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      for (final adapter in interfaces) {
        for (final address in adapter.addresses) {
          // 169.254.x.x: the adapter got no address from the network - no phone can reach it.
          if (address.address.startsWith('169.254.')) continue;
          found.add(WifiTillAddress(address: address.address, adapter: adapter.name));
        }
      }
    } catch (_) {}
    found.sort((a, b) => _rank(a).compareTo(_rank(b)));
    return found;
  }

  /// Home and shop routers hand out 192.168.x.x, then 10.x.x.x, then 172.16-31.x.x; a Wi-Fi adapter before a cable one
  /// before anything else (a VPN, a virtual machine's adapter).
  int _rank(WifiTillAddress address) {
    final ip = address.address;
    final parts = ip.split('.').map(int.tryParse).toList();
    final private = ip.startsWith('192.168.')
        ? 0
        : ip.startsWith('10.')
            ? 1
            : (parts.length == 4 && parts[0] == 172 && (parts[1] ?? 0) >= 16 && (parts[1] ?? 0) <= 31)
                ? 2
                : 3;
    final name = address.adapter.toLowerCase();
    final kind = name.contains('wi-fi') || name.contains('wifi') || name.contains('wlan') || name.contains('wireless')
        ? 0
        : name.contains('ethernet') || name.startsWith('eth') || name.startsWith('en')
            ? 1
            : 2;
    return private * 10 + kind;
  }

  @override
  Future<bool> inboxInUse() async {
    await _serial(_readSettings);
    if (_enabled) return true;
    try {
      return await File(_FileInboxStorage.pathIn(await _directory())).exists();
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    unawaited(_stop());
    super.dispose();
  }
}

/// The inbox as a file next to the app's database. Written to a new file first, then moved over the old one: a power cut
/// mid-write leaves the old file, never half a file.
class _FileInboxStorage implements WifiTillInboxStorage {
  _FileInboxStorage(this._directory);
  final Future<Directory> Function() _directory;

  static String pathIn(Directory directory) => '${directory.path}${Platform.pathSeparator}wifi_till_inbox.json';

  Future<File> _file() async {
    final directory = await _directory();
    if (!await directory.exists()) await directory.create(recursive: true);
    return File(pathIn(directory));
  }

  @override
  Future<String?> read() async {
    final file = await _file();
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> write(String data) async {
    final file = await _file();
    final fresh = File('${file.path}.new');
    await fresh.writeAsString(data, flush: true);
    await fresh.rename(file.path);
  }

  @override
  Future<void> keepUnreadable() async {
    final file = await _file();
    if (await file.exists()) {
      await file.copy('${file.path}.unreadable-${DateTime.now().millisecondsSinceEpoch}');
    }
  }
}

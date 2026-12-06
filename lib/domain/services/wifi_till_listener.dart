import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/secure_storage_provider.dart';
import 'mpesa_sms.dart';
import 'wifi_till_inbox.dart';
import 'wifi_till_listener_stub.dart'
    if (dart.library.io) 'wifi_till_listener_native.dart';

/// The port the till phone sends payment messages to (TCP, HTTP), and asks on where this device is (UDP). LAN sync uses
/// 47824 and the discovery service 47823.
const wifiTillPort = 47825;

/// "Over the shop's Wi-Fi" on THIS device: it receives the till phone's M-Pesa messages itself, on the shop's network, and
/// keeps them in a [WifiTillInbox] the shop's tills check payments against - with or without the internet.
///
/// Only a PC or phone app can (a web page cannot listen on the network). The setting, and the key the till phone proves
/// itself with, are kept in secure storage; once on, the device listens whenever the app is open.
abstract class WifiTillListener extends ChangeNotifier {
  /// False on the web.
  bool get supported;

  WifiTillInbox get inbox;

  /// The owner turned it on (it may still have failed to start: see [error]).
  bool get enabled;

  /// Taking messages right now.
  bool get listening;

  /// Why it is not listening although [enabled] (the port is taken, say); null otherwise.
  String? get error;

  /// The key the till phone sends with each message (or signs it with); null before it was first turned on.
  String? get key;

  /// The till phone's messages, and the answers given, since the app started - newest first, at most 20.
  List<WifiTillPhoneMessage> get recentMessages;

  /// Reads the setting and starts listening when it is on. Call once at startup; safe to call again.
  Future<void> startIfEnabled();

  /// Turns it on (a key is made the first time) and starts listening.
  Future<void> enable();

  /// Stops listening and turns it off. The inbox stays (codes used stay used); the key too, so turning it on again needs no
  /// new phone setup.
  Future<void> disable();

  /// A new key: the old one stops working at once, so the till phone must be set up again.
  Future<void> replaceKey();

  /// This device's addresses on its networks (the till phone sends to one of these), the likely shop network first.
  Future<List<WifiTillAddress>> addresses();

  /// Whether the inbox holds anything (it was turned on at some point): the reporter only works where it does.
  Future<bool> inboxInUse();
}

final wifiTillListenerProvider = Provider<WifiTillListener>((ref) {
  final listener = createWifiTillListener(ref.read(secureStorageProvider));
  ref.onDispose(listener.dispose);
  return listener;
});

class WifiTillAddress {
  const WifiTillAddress({required this.address, required this.adapter});
  final String address;

  /// The network adapter's name as the system gives it ("Wi-Fi", "Ethernet", "wlan0").
  final String adapter;
}

class WifiTillPhoneMessage {
  const WifiTillPhoneMessage({required this.at, required this.answer, this.code});
  final DateTime at;

  /// What was made of it: recorded | already_have_it | not_a_payment | from_a_person | no_sender | too_many | too_long |
  /// bad_key | test.
  final String answer;

  /// The M-Pesa code, when it was a payment.
  final String? code;
}

/// A new key: "nwk_" and 48 hex characters (192 random bits). A shop server key starts "npk_": the two never mix up.
String newWifiTillKey([Random? random]) {
  final source = random ?? Random.secure();
  final bytes = List<int>.generate(24, (_) => source.nextInt(256));
  return 'nwk_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
}

bool isWifiTillKey(String key) => RegExp(r'^nwk_[a-f0-9]{48}$').hasMatch(key);

/// How a phone app signs a message instead of sending the key itself: hex HMAC-SHA256 with the key, over
/// "nexapos-wifi-v1", the sender and the text, one per line. (An iPhone Shortcut cannot sign: it sends the key.)
String wifiTillSignature(String key, String sender, String text) =>
    Hmac(sha256, utf8.encode(key)).convert(utf8.encode('nexapos-wifi-v1\n$sender\n$text')).toString();

/// A short public name for a key (first 8 hex characters of its SHA-256): a phone looking for this device on the network
/// checks it is the one it was set up with, without the key ever being sent.
String wifiTillKeyId(String key) => sha256.convert(utf8.encode(key)).toString().substring(0, 8);

/// The page the till phone opens to be set up (by scanning a code, or the link pasted into the Android app). Everything
/// goes after the #, which a browser never sends to a server.
String wifiTillSetupLink({required String key, required String address}) =>
    'https://nexapos.cc/lite/phone.html#w=$key&a=$address';

/// The longest request the till phone may send - the shop server's limit.
const wifiTillMaxBody = 16384;

/// One request from the till phone, answered - kept apart from the network so it can be tested on its own.
///
/// POST /payment with JSON (or a form) - `text`, `sender`, and `key` (iPhone) or `sig` (the Android app, see
/// [wifiTillSignature]); field names in any case, as an iPhone capitalises what is typed. `test: true` checks the address
/// and key without passing a message on. GET / answers with a line saying this is where payments go (to check the address
/// from the phone's browser).
///
/// [remoteAddress] and [userAgent]: where the request came from and the program that sent it, kept with the message (see
/// WifiTillSource) - a message that comes another way than the till phone's own is flagged for the owner.
///
/// Returns the HTTP status, the content type and the body.
Future<({int status, String contentType, String body, WifiTillPhoneMessage? message})> answerTillPhone({
  required String key,
  required WifiTillInbox inbox,
  required String method,
  required String path,
  required List<int> body,
  required DateTime now,
  String? remoteAddress,
  String? userAgent,
}) async {
  if (method == 'GET' && (path == '/' || path == '')) {
    return (
      status: 200,
      contentType: 'text/plain; charset=utf-8',
      body: 'NexaPOS is receiving M-Pesa payments on this device. The till phone sends its messages to this address.\n',
      message: null,
    );
  }
  if (path != '/payment') {
    return (status: 404, contentType: 'application/json', body: _json(false, 'not_found', 'Send messages to /payment.'), message: null);
  }
  if (method != 'POST') {
    return (status: 405, contentType: 'application/json', body: _json(false, 'bad_request', 'Send messages with POST.'), message: null);
  }
  if (body.length > wifiTillMaxBody) {
    return (status: 422, contentType: 'application/json', body: _json(false, 'too_long', 'That is too long to be an SMS.'), message: null);
  }

  final Map<String, Object?> fields;
  try {
    fields = _fields(utf8.decode(body, allowMalformed: true));
  } on FormatException {
    return (status: 422, contentType: 'application/json', body: _json(false, 'bad_request', 'Send "key" and "text".'), message: null);
  }
  final text = fields['text'];
  final sender = fields['sender'];
  final senderText = sender is String ? _firstRunes(sender, 200) : null;
  final givenKey = fields['key'];
  final signature = fields['sig'];

  String? kind;
  if (givenKey is String && _same(givenKey.trim(), key)) {
    kind = 'key';
  } else if (signature is String &&
      text is String &&
      _same(signature.trim().toLowerCase(), wifiTillSignature(key, senderText ?? '', text))) {
    kind = 'app';
  }
  if (kind == null) {
    return (
      status: 401,
      contentType: 'application/json',
      body: _json(false, 'bad_key', 'This phone is not set up for this device (the key is not right). Set it up again.'),
      message: WifiTillPhoneMessage(at: now, answer: 'bad_key'),
    );
  }
  if (fields['test'] == true || fields['test'] == 'true') {
    return (
      status: 200,
      contentType: 'application/json',
      body: jsonEncode({'success': true, 'test': true}),
      message: WifiTillPhoneMessage(at: now, answer: 'test'),
    );
  }
  if (text is! String || text.trim().isEmpty) {
    return (
      status: 422,
      contentType: 'application/json',
      body: _json(false, 'bad_request', 'Send "key" (this phone\'s key) and "text" (the SMS).'),
      message: null,
    );
  }
  try {
    final result = await inbox.ingest(
      text,
      sender: senderText,
      source: WifiTillSource(kind: kind, agent: wifiTillAgent(userAgent), address: (remoteAddress ?? '').trim()),
    );
    return (
      status: 200,
      contentType: 'application/json',
      body: jsonEncode({'success': true, 'recorded': result.recorded, 'reason': result.reason}),
      message: WifiTillPhoneMessage(at: now, answer: result.reason, code: _codeOf(text)),
    );
  } on WifiTillRefusal catch (refused) {
    return (
      status: refused.status,
      contentType: 'application/json',
      body: _json(false, refused.reason, refused.message),
      message: WifiTillPhoneMessage(at: now, answer: refused.reason),
    );
  }
}

String? _codeOf(String text) => MpesaSms.parse(text)?.code;

/// The kind of program a User-Agent names, in a word a shop owner can read - what WifiTillSource compares (a version
/// changes with every update, the program does not): '' when there is none (the Android app sends none), "iPhone" for an
/// iPhone Shortcut (whether it runs in the background or in the Shortcuts app), "a web browser", "curl", ...
String wifiTillAgent(String? userAgent) {
  final agent = (userAgent ?? '').trim();
  if (agent.isEmpty) return '';
  final lower = agent.toLowerCase();
  if (lower.contains('shortcut') || lower.contains('cfnetwork') || lower.contains('darwin')) return 'iPhone';
  if (lower.startsWith('mozilla') || lower.startsWith('opera')) return 'a web browser';
  if (lower.startsWith('dalvik') || lower.startsWith('okhttp')) return 'Android';
  if (lower.startsWith('curl')) return 'curl';
  if (lower.contains('python')) return 'Python';
  if (lower.contains('powershell')) return 'PowerShell';
  return RegExp(r'^[A-Za-z][A-Za-z0-9._-]{0,29}').firstMatch(agent)?.group(0) ?? 'another program';
}

String _json(bool success, String reason, String message) =>
    jsonEncode({'success': success, 'reason': reason, 'message': message});

/// The request's fields by lower-case, trimmed name (the first of a name wins): JSON, or a form.
Map<String, Object?> _fields(String raw) {
  Map<Object?, Object?> named;
  final trimmed = raw.trim();
  if (trimmed.startsWith('{')) {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) throw const FormatException('Not an object.');
    named = decoded;
  } else {
    named = Uri.splitQueryString(trimmed);
  }
  final fields = <String, Object?>{};
  for (final entry in named.entries) {
    fields.putIfAbsent(entry.key.toString().trim().toLowerCase(), () => entry.value);
  }
  return fields;
}

/// Compares two texts in a time that does not depend on where they first differ.
bool _same(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  var diff = x.length ^ y.length;
  for (var i = 0; i < x.length && i < y.length; i++) {
    diff |= x[i] ^ y[i];
  }
  return diff == 0;
}

String _firstRunes(String value, int count) {
  final runes = value.runes.toList();
  return runes.length <= count ? value : String.fromCharCodes(runes.take(count));
}

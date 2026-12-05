import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'platform_http_client.dart';

/// An Android phone passing the till's M-Pesa / bank payment messages on to the shop, like the iPhone Shortcut does.
/// The passing on itself is native (android/.../SmsForwarding.kt): Android hands every text message to it even when
/// NexaPOS is closed, and only payment messages from NAMED senders (MPESA, a bank - never a phone number) leave the
/// phone. This side switches it on and off and reads how it is going.

/// Whether this device can pass messages on (an Android phone or tablet; not the web, not a PC, not an iPhone).
bool get smsForwardingSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// The till-phone key in [input] - the key itself, or the set-up link the PC shows (…phone.html#k=KEY) - or null.
String? tillPhoneKeyFrom(String input) => RegExp(r'npk_[0-9a-fA-F]{16,128}').firstMatch(input.trim())?.group(0);

/// The shop PC's Wi-Fi key and address in [input] - the set-up link the PC shows (…phone.html#w=KEY&a=ADDRESS:PORT) -
/// or null. The same rule as the phone's native side (WifiTillSender.setupFrom).
({String key, String address})? wifiTillSetupFrom(String input) {
  final text = input.trim();
  final key = RegExp(r'(?:^|[#&?\s])w=(nwk_[0-9a-f]{48})(?:$|[&\s])').firstMatch(text)?.group(1);
  final address = RegExp(r'(?:^|[#&?\s])a=([0-9.]+:[0-9]{1,5})(?:$|[&\s])').firstMatch(text)?.group(1);
  if (key == null || address == null) return null;
  final parts = address.split(':');
  final octets = parts[0].split('.');
  final port = int.tryParse(parts[1]) ?? 0;
  if (octets.length != 4 || octets.any((o) => o.isEmpty || o.length > 3 || int.parse(o) > 255) || port < 1 || port > 65535) {
    return null;
  }
  return (key: key, address: address);
}

/// Where a phone sends each message (the same address the iPhone Shortcut uses).
String paymentIngestAddress([String baseUrl = nexaposPlatformBaseUrl]) => '$baseUrl?action=payment_inbox_ingest';

/// How passing on is going on this phone.
class SmsForwardingStatus {
  const SmsForwardingStatus({
    required this.enabled,
    required this.permission,
    this.keyEnd,
    this.lastAt,
    this.lastSender,
    this.lastResult,
    this.passedOn = 0,
    this.waiting = 0,
    this.sdk = 0,
    this.wifiEnabled = false,
    this.wifiAddress,
    this.wifiKeyEnd,
    this.wifiLastAt,
    this.wifiLastResult,
    this.wifiPassedOn = 0,
    this.wifiWaiting = 0,
  });

  /// Switched on (whatever the permission says).
  final bool enabled;

  /// Android lets NexaPOS receive text messages.
  final bool permission;

  /// The last four characters of the key in use, to tell keys apart.
  final String? keyEnd;
  final DateTime? lastAt;
  final String? lastSender;

  /// The shop's answer for the last message (recorded, already_have_it, not_a_payment, from_a_person, …) or the
  /// phone's own word (waiting, key_refused, gave_up).
  final String? lastResult;

  /// Messages the shop took as payments (or already had).
  final int passedOn;

  /// Messages waiting for internet.
  final int waiting;

  /// Android's API level (33 and up: a phone that did not get NexaPOS from a store asks once to allow "restricted
  /// settings" before the SMS permission can be given).
  final int sdk;

  /// Over the shop's Wi-Fi, to the PC: switched on (apart from passing on to the shop server).
  final bool wifiEnabled;

  /// The PC's address and port ("192.168.1.10:47825"); the phone updates it when the PC moves.
  final String? wifiAddress;
  final String? wifiKeyEnd;
  final DateTime? wifiLastAt;

  /// The PC's answer for the last message (as [lastResult]), or the phone's own word.
  final String? wifiLastResult;
  final int wifiPassedOn;

  /// Messages waiting for the PC.
  final int wifiWaiting;

  /// Working: switched on and allowed to receive messages.
  bool get working => enabled && permission;

  factory SmsForwardingStatus.fromMap(Map<Object?, Object?> map) {
    int number(Object? value) => value is int ? value : (value is num ? value.toInt() : 0);
    final lastAt = map['lastAt'];
    return SmsForwardingStatus(
      enabled: map['enabled'] == true,
      permission: map['permission'] == true,
      keyEnd: map['keyEnd'] as String?,
      lastAt: lastAt is num ? DateTime.fromMillisecondsSinceEpoch(lastAt.toInt()) : null,
      lastSender: map['lastSender'] as String?,
      lastResult: map['lastResult'] as String?,
      passedOn: number(map['passedOn']),
      waiting: number(map['waiting']),
      sdk: number(map['sdk']),
      wifiEnabled: map['wifiEnabled'] == true,
      wifiAddress: map['wifiAddress'] as String?,
      wifiKeyEnd: map['wifiKeyEnd'] as String?,
      wifiLastAt: map['wifiLastAt'] is num ? DateTime.fromMillisecondsSinceEpoch((map['wifiLastAt'] as num).toInt()) : null,
      wifiLastResult: map['wifiLastResult'] as String?,
      wifiPassedOn: number(map['wifiPassedOn']),
      wifiWaiting: number(map['wifiWaiting']),
    );
  }
}

/// What the last message's result means, in a sentence.
String smsForwardingResultWords(String? result) => switch (result) {
      'recorded' => 'Recorded as a payment received.',
      'already_have_it' => 'The shop already had it (another phone, or the same message twice).',
      'not_a_payment' => 'Not a payment received, so the shop ignored it.',
      'from_a_person' => 'It came from a person\'s number, so the shop refused it.',
      'no_sender' => 'It came without a sender, so the shop refused it.',
      'waiting' => 'Waiting for internet - it is sent as soon as the phone is online.',
      'key_refused' => 'The shop refused this phone\'s key. Set the phone up again (Settings > M-Pesa Till Phone on the PC).',
      'gave_up' => 'The shop could not be reached for over a day, so it was not sent.',
      null || '' => 'Nothing passed on yet.',
      _ => 'The shop answered: $result.',
    };

/// What the last message sent to the shop's PC over the Wi-Fi came to, in a sentence.
String smsForwardingWifiResultWords(String? result) => switch (result) {
      'recorded' => 'The PC recorded it as a payment received.',
      'already_have_it' => 'The PC already had it.',
      'not_a_payment' => 'Not a payment received, so the PC ignored it.',
      'from_a_person' => 'It came from a person\'s number, so the PC refused it.',
      'no_sender' => 'It came without a sender, so the PC refused it.',
      'waiting' => 'Waiting for the PC - it is tried again by itself.',
      'key_refused' => 'The PC refused this phone\'s key. Set the phone up again from the PC.',
      'gave_up' => 'The PC could not be reached for about 40 minutes, so it was not sent to the PC (the shop server still '
          'gets it).',
      null || '' => 'Nothing sent to the PC yet.',
      _ => 'The PC answered: $result.',
    };

/// The native side, through its channel.
class SmsForwarding {
  const SmsForwarding([this._channel = const MethodChannel('com.nexapos/sms_forwarding')]);
  final MethodChannel _channel;

  Future<SmsForwardingStatus> status() async {
    final map = await _channel.invokeMethod<Map<Object?, Object?>>('status');
    return SmsForwardingStatus.fromMap(map ?? const {});
  }

  /// Switches passing on on with [key], sending to [address]. False when the key is not a till-phone key.
  Future<bool> enable({required String key, required String address}) async =>
      await _channel.invokeMethod<bool>('enable', {'key': key, 'address': address}) ?? false;

  Future<void> disable() => _channel.invokeMethod<void>('disable');

  /// Switches passing on to the shop's PC over the Wi-Fi on, with the set-up [link] the PC shows. False when it is not
  /// such a link.
  Future<bool> enableWifi(String link) async => await _channel.invokeMethod<bool>('enableWifi', {'link': link}) ?? false;

  Future<void> disableWifi() => _channel.invokeMethod<void>('disableWifi');

  /// Asks the PC whether it takes this phone (address and key), finding it again on the network when it moved. [status]
  /// null: the PC could not be reached.
  Future<({int? status, String reason, String? address})> testWifi() async {
    final map = await _channel.invokeMethod<Map<Object?, Object?>>('testWifi') ?? const {};
    final status = map['status'];
    return (
      status: status is int ? status : null,
      reason: map['reason'] is String ? map['reason'] as String : '',
      address: map['address'] as String?,
    );
  }

  /// Asks Android for permission to receive text messages. True when it is (now) allowed.
  Future<bool> requestPermission() async => await _channel.invokeMethod<bool>('requestPermission') ?? false;

  /// Opens NexaPOS's App info page (for "Allow restricted settings" and the SMS permission).
  Future<bool> openAppSettings() async => await _channel.invokeMethod<bool>('openAppSettings') ?? false;
}

final smsForwardingProvider = Provider<SmsForwarding>((ref) => const SmsForwarding());

/// What the shop said about a till-phone key.
enum TillKeyCheck { works, refused, unknown }

/// Asks the shop whether [key] is a phone it knows, by passing on a message that is not a payment (the shop answers
/// "not a payment" for a known key and refuses an unknown one). [unknown] when the shop cannot be reached.
Future<TillKeyCheck> checkTillPhoneKey(http.Client client, {required String address, required String key}) async {
  try {
    final response = await client
        .post(
          Uri.parse(address),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({'key': key, 'text': 'NexaPOS: checking this phone', 'sender': 'NexaPOS'}),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode >= 200 && response.statusCode < 300) return TillKeyCheck.works;
    if (response.statusCode == 401 || response.statusCode == 403) return TillKeyCheck.refused;
    return TillKeyCheck.unknown;
  } on Object {
    return TillKeyCheck.unknown;
  }
}

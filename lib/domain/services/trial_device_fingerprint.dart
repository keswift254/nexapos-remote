import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'trial_device_fingerprint_native.dart'
    if (dart.library.js_interop) 'trial_device_fingerprint_web.dart'
    as source;

/// What the free trial sends the license server so a device gets its trial once (owner, 2026-12-04).
///
/// The trial is once per device ID, but the device ID is made by NexaPOS and changes when the app is reinstalled, so
/// the license server also gets [machineKey]: a one-way hash of the phone's or PC's own hardware ID (Android's
/// ANDROID_ID, Windows' MachineGuid), which a reinstall does not change. Only the hash leaves the device, salted with
/// a NexaPOS-only prefix so it cannot be matched with any other list of the same IDs. Null where there is no such ID
/// (the web version) - the license server then limits trials per internet address instead.
class TrialDeviceFingerprint {
  const TrialDeviceFingerprint();

  Future<String?> machineKey() async {
    final raw = (await source.rawMachineId())?.trim().toLowerCase() ?? '';
    if (raw.isEmpty) return null;
    return sha256.convert(utf8.encode('nexapos-trial-v1:$raw')).toString();
  }

  /// android, windows, web, ios, macos or linux.
  String get platform => source.platformName();
}

final trialDeviceFingerprintProvider = Provider<TrialDeviceFingerprint>(
  (ref) => const TrialDeviceFingerprint(),
);

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:win32/win32.dart';

const _channel = MethodChannel('com.nexapos/app_info');

/// The phone's or PC's own hardware ID (see TrialDeviceFingerprint), or null when there is none or it cannot be read.
/// Never throws.
Future<String?> rawMachineId() async {
  try {
    if (Platform.isAndroid) return await _channel.invokeMethod<String>('machineId');
    if (Platform.isWindows) return _windowsMachineGuid();
  } on Object {
    // No ID: the trial is still offered, the license server just counts it per address.
  }
  return null;
}

/// HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid - set when Windows is installed, the same for every user and app on
/// the PC. NexaPOS is a 64-bit program, so this reads the 64-bit registry, where Windows keeps it.
String? _windowsMachineGuid() => using((arena) {
  const chars = 128;
  final size = arena<Uint32>()..value = chars * 2;
  final data = arena<Uint16>(chars);
  final result = RegGetValue(
    HKEY_LOCAL_MACHINE,
    arena.pcwstr(r'SOFTWARE\Microsoft\Cryptography'),
    arena.pcwstr('MachineGuid'),
    RRF_RT_REG_SZ,
    null,
    data.cast(),
    size,
  );
  if (result != ERROR_SUCCESS) return null;
  return data.cast<Utf16>().toDartString();
});

String platformName() {
  if (Platform.isAndroid) return 'android';
  if (Platform.isWindows) return 'windows';
  if (Platform.isIOS) return 'ios';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isLinux) return 'linux';
  return '';
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/domain/services/trial_device_fingerprint.dart';
import 'package:nexapos_mobile/domain/services/trial_device_fingerprint_native.dart' as native;

/// The free trial's machine key (owner, 2026-12-04): a salted one-way hash of the PC's or phone's own hardware ID.
void main() {
  test('on Windows the hardware ID is the PC\'s MachineGuid, read from the 64-bit registry', () async {
    final raw = await native.rawMachineId();
    final reg = await Process.run('reg', [r'query', r'HKLM\SOFTWARE\Microsoft\Cryptography', '/v', 'MachineGuid', '/reg:64']);
    final expected = RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)').firstMatch('${reg.stdout}')!.group(1);
    expect(raw, expected);
    expect(native.platformName(), 'windows');
  }, skip: !Platform.isWindows ? 'Windows only' : false);

  test('the machine key is a 64-character hash, the same every time, and never the ID itself', () async {
    const fingerprint = TrialDeviceFingerprint();
    final key = await fingerprint.machineKey();
    if (Platform.isWindows) {
      expect(key, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(await fingerprint.machineKey(), key);
      expect(key, isNot(contains((await native.rawMachineId())!.toLowerCase())));
    } else {
      // No hardware ID in a plain test run elsewhere: no key, and the license server counts the trial per address.
      expect(key, isNull);
    }
  });
}

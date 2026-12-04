/// A browser has no hardware ID NexaPOS can read (see TrialDeviceFingerprint): the license server limits web trials per
/// internet address instead.
Future<String?> rawMachineId() async => null;

String platformName() => 'web';

import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/secure_storage_provider.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/monotonic_clock.dart';
import 'package:nexapos_mobile/data/licensing/license_gateway.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/trial_device_fingerprint.dart';
import '../../support/fake_monotonic_clock.dart';
import '../../support/fake_secure_storage.dart';

const _machineKey = 'ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12';

class _FakeFingerprint implements TrialDeviceFingerprint {
  const _FakeFingerprint({this.key = _machineKey});

  final String? key;

  @override
  Future<String?> machineKey() async => key;

  @override
  String get platform => 'android';
}

/// The free trial (owner, 2026-12-04): 3 hours, once per device, one device and cash only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(installFakeSecureStorage);

  late FixedClock clock;
  late FakeMonotonicClock mono;
  late ProviderContainer container;
  late LicenseService service;
  late List<http.Request> requests;
  // What the license server answers, per action.
  late http.Response Function(http.Request) startTrialAnswer;
  late http.Response Function(http.Request) verifyAnswer;
  late http.Response Function(http.Request) activateAnswer;

  http.Response json(Map<String, dynamic> body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  void build({TrialDeviceFingerprint fingerprint = const _FakeFingerprint()}) {
    container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWith((ref) {
        final db = AppDatabase(NativeDatabase.memory());
        ref.onDispose(db.close);
        return db;
      }),
      licenseGatewayProvider.overrideWith((ref) => LicenseGateway(MockClient((request) async {
        requests.add(request);
        return switch (request.url.queryParameters['action']) {
          'start_trial' => startTrialAnswer(request),
          'verify' => verifyAnswer(request),
          'activate' => activateAnswer(request),
          _ => json({'success': false, 'message': 'unexpected'}, 404),
        };
      }))),
      clockProvider.overrideWith((ref) => clock),
      monotonicClockProvider.overrideWithValue(mono),
      trialDeviceFingerprintProvider.overrideWithValue(fingerprint),
    ]);
    addTearDown(container.dispose);
    service = container.read(licenseServiceProvider);
  }

  Future<String?> stored(String key) => container.read(secureStorageProvider).read(key: key);

  setUp(() {
    clock = FixedClock(DateTime.utc(2026, 12, 4, 9));
    mono = FakeMonotonicClock();
    requests = [];
    startTrialAnswer = (_) => json({
          'success': true,
          'activation_token': 't' * 64,
          'valid_until': '2026-12-04 12:00:00',
          'trial': true,
          'trial_hours': 3,
          'resumed': false,
        });
    verifyAnswer = (_) => json({'success': true, 'valid': true, 'valid_until': '2026-12-04 12:00:00', 'trial': true});
    activateAnswer = (_) => json({'success': true, 'activation_token': 'p' * 64, 'valid_until': '2027-03-04 12:00:00'});
    build();
  });

  /// Time really passing: the device's date and the tamper-proof stopwatch both move.
  void pass(Duration duration) {
    clock.advance(duration);
    mono.advance(duration);
  }

  test('a new device is offered the trial, and starting it asks the license server with its device and machine', () async {
    expect(await service.trialOffered, isTrue);

    final result = await service.startTrial();

    expect(result.when(ok: (_) => 'ok', failure: (m) => m), 'ok');
    final start = requests.single;
    expect(start.method, 'POST');
    expect(start.url.queryParameters['action'], 'start_trial');
    final body = jsonDecode(start.body) as Map<String, dynamic>;
    expect(body['device_id'], await container.read(syncMetadataProvider).deviceId());
    expect(body['machine_key'], _machineKey);
    expect(body['platform'], 'android');
  });

  test('no machine key (the web): the request simply has none', () async {
    build(fingerprint: const _FakeFingerprint(key: null));
    await service.startTrial();

    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body.containsKey('machine_key'), isFalse);
  });

  test('while the trial runs: licensed, 3 hours counting down, limits on, never shared, not offered again', () async {
    await service.startTrial();

    expect(await service.hasValidCachedLicense(), isTrue);
    expect(await service.isOnTrial(), isTrue);
    expect(await service.trialLimitsApply(), isTrue);
    expect(await service.trialUsed, isTrue);
    expect(await service.trialOffered, isFalse);
    expect(await service.trialRemaining(), const Duration(hours: 3));
    expect(await service.leaseToShare(), isNull, reason: 'a trial is never the shop license to pass on');

    pass(const Duration(minutes: 40));
    expect(await service.trialRemaining(), const Duration(hours: 2, minutes: 20));

    final status = await service.currentStatus(askServer: false);
    expect(status.state, LicenseState.active);
    expect(status.trial, isTrue);
  });

  test('the server refusing (already used) is shown in its words, and nothing is saved', () async {
    startTrialAnswer = (_) => json({
          'success': false,
          'reason': 'trial_used',
          'message': 'This device has already used its free trial. Buy a license to keep using NexaPOS.',
        }, 409);

    final result = await service.startTrial();

    expect(result.when(ok: (_) => 'ok', failure: (m) => m), contains('already used its free trial'));
    expect(await stored('nexapos.license.activationToken'), isNull);
    expect(await service.isOnTrial(), isFalse);
    expect(await service.hasValidCachedLicense(), isFalse);
    expect(await service.trialUsed, isFalse, reason: 'only a trial that started counts as used here');
  });

  test('an answer without an end date is not taken as a trial (it would never expire)', () async {
    startTrialAnswer = (_) => json({'success': true, 'activation_token': 't' * 64, 'valid_until': null, 'trial': true});

    final result = await service.startTrial();

    expect(result.when(ok: (_) => 'ok', failure: (m) => m), isNot('ok'));
    expect(await stored('nexapos.license.activationToken'), isNull);
  });

  test('offline: says so, nothing saved', () async {
    startTrialAnswer = (_) => throw const SocketException('no internet');

    final result = await service.startTrial();

    expect(result.when(ok: (_) => 'ok', failure: (m) => m), contains('Could not reach the license server'));
    expect(await service.isOnTrial(), isFalse);
  });

  test('a device that holds a license is not given a trial, nor offered one', () async {
    await service.activate('PAID1');

    expect(await service.trialOffered, isFalse);
    final result = await service.startTrial();
    expect(result.when(ok: (_) => 'ok', failure: (m) => m), 'This device already has a license.');
    expect(requests.where((r) => r.url.queryParameters['action'] == 'start_trial'), isEmpty);
  });

  test('a device whose license ended, or that joined a shop, or was removed from one, is not offered a trial', () async {
    final storage = container.read(secureStorageProvider);
    await storage.write(
      key: 'nexapos.license.lastEnd',
      value: jsonEncode(
        LicenseEnd(reason: LicenseEndReason.expired, noticedAt: DateTime.utc(2026, 12, 1)).toJson(),
      ),
    );
    expect(await service.trialOffered, isFalse);
    await storage.delete(key: 'nexapos.license.lastEnd');
    expect(await service.trialOffered, isTrue);

    await storage.write(
      key: 'nexapos.license.shopMembership',
      value: jsonEncode({'shopId': 7, 'deviceId': 'd', 'verifiedAt': clock.now().toIso8601String(), 'blocked': false}),
    );
    expect(await service.trialOffered, isFalse);
    await storage.write(key: 'nexapos.license.shopMembership', value: jsonEncode({'blocked': true}));
    expect(await service.trialOffered, isFalse);
  });

  test('a device on its trial that joins a licensed shop is not held to the trial limits there', () async {
    await service.startTrial();
    await container.read(secureStorageProvider).write(
          key: 'nexapos.license.shopMembership',
          value: jsonEncode({'shopId': 7, 'deviceId': 'd', 'verifiedAt': clock.now().toIso8601String(), 'blocked': false}),
        );

    expect(await service.isOnTrial(), isTrue);
    expect(await service.trialLimitsApply(), isFalse);
  });

  test('the trial running out (the server says so) locks the app with "trial ended", and it is not offered again', () async {
    await service.startTrial();
    pass(const Duration(hours: 3, minutes: 1));
    verifyAnswer = (_) => json({'success': true, 'valid': false, 'valid_until': '2026-12-04 12:00:00', 'trial': true});

    await service.backgroundVerify();

    expect(await stored('nexapos.license.activationToken'), isNull);
    expect(await service.hasValidCachedLicense(), isFalse);
    expect(await service.isOnTrial(), isFalse);
    expect((await service.endedLicense())!.reason, LicenseEndReason.trialEnded);
    expect(await service.trialUsed, isTrue);
    expect(await service.trialOffered, isFalse);
  });

  test('the trial running out with no internet ends it too, as "trial ended"', () async {
    await service.startTrial();
    verifyAnswer = (_) => throw const SocketException('no internet');

    pass(const Duration(hours: 2, minutes: 59));
    await service.backgroundVerify();
    expect(await service.hasValidCachedLicense(), isTrue, reason: 'a minute is still left');

    pass(const Duration(minutes: 2));
    await service.backgroundVerify();

    expect(await service.hasValidCachedLicense(), isFalse);
    expect(await stored('nexapos.license.activationToken'), isNull);
    expect((await service.endedLicense())!.reason, LicenseEndReason.trialEnded);
    expect(await service.trialOffered, isFalse);
  });

  test('buying a license during the trial lifts its limits at once and the bought license is shared as usual', () async {
    await service.startTrial();
    pass(const Duration(minutes: 30));

    await service.activate('PAID1');

    expect(await service.isOnTrial(), isFalse);
    expect(await service.trialLimitsApply(), isFalse);
    expect(await service.trialUsed, isTrue);
    expect(await service.leaseToShare(), isNotNull);
    final status = await service.currentStatus(askServer: false);
    expect(status.trial, isFalse);

    // The server confirming the bought license keeps it that way.
    verifyAnswer = (_) => json({'success': true, 'valid': true, 'valid_until': '2027-03-04 12:00:00', 'trial': false});
    await service.backgroundVerify();
    expect(await service.isOnTrial(), isFalse);
    expect(await service.hasValidCachedLicense(), isTrue);
  });

  test("the server's word on each check puts the trial flag right; a server that says nothing changes nothing", () async {
    await service.startTrial();

    // An older license server, without the trial: the flag stays.
    verifyAnswer = (_) => json({'success': true, 'valid': true, 'valid_until': '2026-12-04 12:00:00'});
    await service.backgroundVerify();
    expect(await service.isOnTrial(), isTrue);

    // The server says this token is not a trial: the flag goes, and the app is told.
    var changes = 0;
    container.listen(licenseChangeSignalProvider, (_, _) => changes++);
    verifyAnswer = (_) => json({'success': true, 'valid': true, 'valid_until': '2026-12-04 12:00:00', 'trial': false});
    await service.backgroundVerify();
    expect(await service.isOnTrial(), isFalse);
    expect(changes, greaterThan(0));

    // ...and back, if it says it is one.
    changes = 0;
    verifyAnswer = (_) => json({'success': true, 'valid': true, 'valid_until': '2026-12-04 12:00:00', 'trial': true});
    await service.backgroundVerify();
    expect(await service.isOnTrial(), isTrue);
    expect(changes, greaterThan(0));
  });

  test('a lost answer: asking again while the trial runs gets the same trial back', () async {
    startTrialAnswer = (_) => json({
          'success': true,
          'activation_token': 'r' * 64,
          'valid_until': '2026-12-04 12:00:00',
          'trial': true,
          'resumed': true,
        });
    final result = await service.startTrial();

    expect(result.when(ok: (_) => 'ok', failure: (m) => m), 'ok');
    expect(await stored('nexapos.license.activationToken'), 'r' * 64);
    expect(await service.trialRemaining(), const Duration(hours: 3));
  });
}

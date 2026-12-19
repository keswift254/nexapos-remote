import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/data/update/update_gateway.dart';
import 'package:nexapos_mobile/data/update/update_signature.dart';

// Signatures made with openssl over exactly [_expectedText], using the real MAIN
// and BACKUP keys (release-tools/update-signing) and one unrelated key.
const _mainSig =
    'OS+ifipPSr5nQzJYDfvd5KlR79MYveX+//57K8Rhf1rsNtk3O7e3vtdQ8l14r/vEjn6KbWhvFN/XkGkqIyPoCQ==';
const _backupSig =
    'WFXZiegA4yQlBhwuQAC1ESgFJ4FhXrpiMuBh1rNgEsMVJBiuDHZj/oYlBcyWP6kMaJU5uCLmeljVYy9xJ/tjDQ==';
const _strangerSig =
    '1/yfmoi1Gwyl1YS0qw0IsA5+rpKptfj/kTmWf4F8J10xxh9DGiuSZ3SeySDScl1JqL3j8Anf25PlcOfAEufUAw==';

const _host = 'https://nexapos-downloads.condojuniur.workers.dev';
const _expectedText = 'NexaPOS release v1\n'
    'version=2.1.8\n'
    'windows_installer_url=$_host/NexaPOS-Setup-2.1.8.exe\n'
    'windows_installer_sha256=ab220a797bdad6b1b37c7cfcdf5129ac93a42a4c13cd9b28f57d69bf57b37d5a\n'
    'windows_legacy_installer_url=$_host/NexaPOS-Setup-Windows7-8-2.1.8.exe\n'
    'windows_legacy_installer_sha256=ded98f01aebdae224c1baaf806f54c862ee9ea5c3946d2d548924d80e7cc7125\n'
    'android_url=https://pub-2a7877d5b6bf40a18da4c1d6ed977081.r2.dev/NexaPOS-2.1.8.apk\n'
    'android_sha256=63aeedcd06cb66c29753e0fb0ab076aeff63ae573710322fafb9ff65528c66d5\n'
    'patch_from_version=2.1.7\n'
    'android_patch_url=\n'
    'android_patch_sha256=\n'
    'windows_installer_patch_url=$_host/patch-2.1.7-2.1.8.zip\n'
    'windows_installer_patch_sha256=1111111111111111111111111111111111111111111111111111111111111111\n'
    'windows_legacy_installer_patch_url=\n'
    'windows_legacy_installer_patch_sha256=\n'
    'patch_applier_url=$_host/NexaPosPatchApply.exe\n'
    'patch_applier_sha256=2222222222222222222222222222222222222222222222222222222222222222\n';

LatestVersionInfo _release({
  String? signature = _mainSig,
  String version = '2.1.8',
  String windowsInstallerUrl = '$_host/NexaPOS-Setup-2.1.8.exe',
  String windowsInstallerSha256 =
      'ab220a797bdad6b1b37c7cfcdf5129ac93a42a4c13cd9b28f57d69bf57b37d5a',
  String? patchApplierSha256 =
      '2222222222222222222222222222222222222222222222222222222222222222',
}) =>
    LatestVersionInfo(
      version: version,
      windowsInstallerUrl: windowsInstallerUrl,
      windowsInstallerSha256: windowsInstallerSha256,
      windowsLegacyInstallerUrl: '$_host/NexaPOS-Setup-Windows7-8-2.1.8.exe',
      windowsLegacyInstallerSha256:
          'ded98f01aebdae224c1baaf806f54c862ee9ea5c3946d2d548924d80e7cc7125',
      androidUrl: 'https://pub-2a7877d5b6bf40a18da4c1d6ed977081.r2.dev/NexaPOS-2.1.8.apk',
      androidSha256:
          '63aeedcd06cb66c29753e0fb0ab076aeff63ae573710322fafb9ff65528c66d5',
      patchFromVersion: '2.1.7',
      windowsInstallerPatchUrl: '$_host/patch-2.1.7-2.1.8.zip',
      windowsInstallerPatchSha256:
          '1111111111111111111111111111111111111111111111111111111111111111',
      patchApplierUrl: '$_host/NexaPosPatchApply.exe',
      patchApplierSha256: patchApplierSha256,
      releaseSignature: signature,
    );

void main() {
  test('the signed text is exactly what generator.js and sign-release.html sign', () {
    expect(releaseSigningText(_release()), _expectedText);
  });

  test('a release signed with the MAIN key is accepted', () async {
    expect(await isSignedByNexaPos(_release()), isTrue);
  });

  test('a release signed with the BACKUP key is accepted', () async {
    expect(await isSignedByNexaPos(_release(signature: _backupSig)), isTrue);
  });

  test('a signature from any other key is refused', () async {
    expect(await isSignedByNexaPos(_release(signature: _strangerSig)), isFalse);
  });

  test('no signature, an empty one, or garbage is refused', () async {
    expect(await isSignedByNexaPos(_release(signature: null)), isFalse);
    expect(await isSignedByNexaPos(_release(signature: '  ')), isFalse);
    expect(await isSignedByNexaPos(_release(signature: 'not base64 !!')), isFalse);
    expect(await isSignedByNexaPos(_release(signature: 'AAAA')), isFalse);
  });

  test('changing any signed detail breaks the signature', () async {
    expect(
      await isSignedByNexaPos(
        _release(windowsInstallerUrl: 'https://evil.example/NexaPOS-Setup-2.1.8.exe'),
      ),
      isFalse,
    );
    expect(
      await isSignedByNexaPos(
        _release(
          windowsInstallerSha256:
              '0000000000000000000000000000000000000000000000000000000000000000',
        ),
      ),
      isFalse,
    );
    expect(await isSignedByNexaPos(_release(version: '2.1.9')), isFalse);
    expect(
      await isSignedByNexaPos(
        _release(
          patchApplierSha256:
              '3333333333333333333333333333333333333333333333333333333333333333',
        ),
      ),
      isFalse,
    );
  });

  test('hashes are compared in lower case, as the server stores them', () async {
    expect(
      await isSignedByNexaPos(
        _release(
          windowsInstallerSha256:
              'AB220A797BDAD6B1B37C7CFCDF5129AC93A42A4C13CD9B28F57D69BF57B37D5A',
        ),
      ),
      isTrue,
    );
  });

  test('a line break hidden in a value is refused', () async {
    expect(
      await isSignedByNexaPos(_release(version: '2.1.8\nwindows_installer_url=x')),
      isFalse,
    );
  });

  test('the server answer carries the signature through to the release', () {
    final info = _release();
    expect(info.releaseSignature, _mainSig);
  });
}

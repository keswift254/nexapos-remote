import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Provider;

import 'update_gateway.dart';

/// Signed releases (2.1.8+).
///
/// The update details on the license server (where to download the Windows
/// installer and its SHA-256) used to be trusted as they came: whoever held
/// the admin secret could point every Windows till at any program. Now the
/// vendor signs those details on their own PC with a private key that never
/// touches a server (release-tools/update-signing), and a Windows till
/// installs nothing whose details are not signed by one of these two keys.
/// Two, so losing the main key does not end updates: the backup key is kept
/// off that PC.
///
/// The SAME keys are in generator.js and sign-release.html.
const releaseSigningPublicKeys = <String>[
  'CJK7MoefCCPA/oi411rDrxbjjT9kZf0+FXsZfYXIaqQ=', // MAIN
  'kNGIFRoXL4GmMOPDd5ppdEQoHldZy7kIqY3XeM0YTjE=', // BACKUP
];

/// The keys UpdateService trusts. Only tests replace them (with a key they
/// generate themselves, to sign their own fixtures).
final releaseSigningKeysProvider = Provider<List<String>>(
  (ref) => releaseSigningPublicKeys,
);

/// The exact text that is signed: every detail that decides what a till
/// downloads and runs, in a fixed order, one per line. Must match
/// releaseSigningText() in generator.js and the order in sign-release.html.
String releaseSigningText(LatestVersionInfo info) {
  String v(String? value) => (value ?? '').trim();
  final lines = [
    'NexaPOS release v1',
    'version=${v(info.version)}',
    'windows_installer_url=${v(info.windowsInstallerUrl)}',
    'windows_installer_sha256=${v(info.windowsInstallerSha256).toLowerCase()}',
    'windows_legacy_installer_url=${v(info.windowsLegacyInstallerUrl)}',
    'windows_legacy_installer_sha256=${v(info.windowsLegacyInstallerSha256).toLowerCase()}',
    'android_url=${v(info.androidUrl)}',
    'android_sha256=${v(info.androidSha256).toLowerCase()}',
    'patch_from_version=${v(info.patchFromVersion)}',
    'android_patch_url=${v(info.androidPatchUrl)}',
    'android_patch_sha256=${v(info.androidPatchSha256).toLowerCase()}',
    'windows_installer_patch_url=${v(info.windowsInstallerPatchUrl)}',
    'windows_installer_patch_sha256=${v(info.windowsInstallerPatchSha256).toLowerCase()}',
    'windows_legacy_installer_patch_url=${v(info.windowsLegacyInstallerPatchUrl)}',
    'windows_legacy_installer_patch_sha256=${v(info.windowsLegacyInstallerPatchSha256).toLowerCase()}',
    'patch_applier_url=${v(info.patchApplierUrl)}',
    'patch_applier_sha256=${v(info.patchApplierSha256).toLowerCase()}',
  ];
  return '${lines.join('\n')}\n';
}

/// True only when [info] carries a signature, by one of
/// [releaseSigningPublicKeys], over exactly [releaseSigningText]. Never
/// throws: anything odd (no signature, bad base64, a line break hidden in a
/// value) is simply "not signed".
Future<bool> isSignedByNexaPos(
  LatestVersionInfo info, {
  List<String> publicKeys = releaseSigningPublicKeys,
}) async {
  final signatureB64 = (info.releaseSignature ?? '').trim();
  if (signatureB64.isEmpty) return false;
  final text = releaseSigningText(info);
  // Each value is one line of the signed text: a line break inside one could
  // make two different releases read the same.
  if (text.split('\n').length != 18) return false;
  final List<int> signature;
  try {
    signature = base64.decode(signatureB64);
  } catch (_) {
    return false;
  }
  if (signature.length != 64) return false;
  final message = utf8.encode(text);
  final algorithm = Ed25519();
  for (final keyB64 in publicKeys) {
    try {
      final ok = await algorithm.verify(
        message,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(
            base64.decode(keyB64),
            type: KeyPairType.ed25519,
          ),
        ),
      );
      if (ok) return true;
    } catch (_) {
      // a malformed key or signature is just "not this key"
    }
  }
  return false;
}

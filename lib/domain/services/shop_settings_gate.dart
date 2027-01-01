import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/payments/platform_onboarding_gateway.dart';
import '../entities/paystack_credentials.dart';
import 'license_service.dart';
import 'paystack_credentials_service.dart';

/// Who may change the shop's settings (security check 2026-12-30, owner: "do this").
///
/// The shop's settings - the M-Pesa till/paybill printed on every receipt, the price factors, the business name and the
/// rest of business_settings - are changed on the shop's MAIN device only: the shop server refuses them from any other
/// device (such a change would only be set aside on Sync & Invites and never reach the other tills). So a settings screen
/// asks here before it saves, and a joined device says where to change them instead.
///
///  - A device in no shop (nothing to sync to) may always change its own settings.
///  - Otherwise the shop server says whether this is the main device (it can change on another device, so it is asked
///    each time, like the Users screen does).
///  - When the server cannot be reached, a device that founded its shop (it never joined one) may go on - the owner's
///    main PC must not lose its settings screen when the internet is down - and a device that joined a shop may not.
///
/// Till phones (security check 2026-12-30, owner: "do only this") follow the same rule: set up and removed on the main
/// device only - see [tillPhoneRefusal].
final shopSettingsGateProvider = Provider<ShopSettingsGate>((ref) => ShopSettingsGate(ref));

class ShopSettingsGate {
  ShopSettingsGate(this._ref, {this.wait = const Duration(seconds: 8)});

  final Ref _ref;

  /// How long Save waits for the shop server before treating it as unreachable (a server call may otherwise take 25 s).
  final Duration wait;

  static const notMainDevice =
      "The shop's settings are changed on the main device. Change them there and they reach this device.";
  static const joinedOffline =
      "Connect to the internet first: the shop's settings are changed on the main device, and this device could not "
      'check whether it is the main device.';

  static const tillPhoneNotMainDevice =
      "Till phones are set up and removed on the shop's main device only. Do it there. To have an Android phone pass "
      'messages on, paste the key the main device shows into M-Pesa messages from this phone.';

  /// Null when this device may change the shop's settings, otherwise the words to show.
  Future<String?> refusal() async {
    switch (await _ask()) {
      case _Answer.mayChange:
        return null;
      case _Answer.notMainDevice:
        return notMainDevice;
      case _Answer.couldNotCheck:
        return await _ref.read(licenseServiceProvider).isJoinedMember ? joinedOffline : null;
    }
  }

  /// Null when this device may set a till phone up or remove one, otherwise the words to show. Only the server's "not the
  /// main device" refuses here: when the server cannot be reached, the set-up itself cannot work and says so.
  Future<String?> tillPhoneRefusal() async => await _ask() == _Answer.notMainDevice ? tillPhoneNotMainDevice : null;

  Future<_Answer> _ask() async {
    // This only spares a joined device a change the shop server would refuse: the server is what refuses it. So when this
    // device's shop connection cannot even be read, the screen is not blocked over it.
    final PaystackCredentials credentials;
    try {
      credentials = await _ref.read(paystackCredentialsServiceProvider).load();
    } catch (_) {
      return _Answer.mayChange;
    }
    if (!credentials.isConfigured) return _Answer.mayChange;
    try {
      final status = await _ref
          .read(platformOnboardingGatewayProvider)
          .getClientStatus(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey)
          .timeout(wait);
      return status.isOwner ? _Answer.mayChange : _Answer.notMainDevice;
    } catch (_) {
      return _Answer.couldNotCheck;
    }
  }
}

enum _Answer { mayChange, notMainDevice, couldNotCheck }

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/secure_storage_provider.dart';

part 'app_lock_settings.g.dart';

const _appLockMinutesKey = 'nexapos.security.appLockMinutes';

/// "Never": no timer and no lock when the app is left - NexaPOS locks only when
/// it is closed (the signed-in user is kept for the running app only) or the
/// user signs out. 0 means "immediately when the app is left".
const appLockNever = -1;
const _allowedLockMinutes = {appLockNever, 0, 1, 5, 30};

@Riverpod(keepAlive: true)
class AppLockSettings extends _$AppLockSettings {
  @override
  int build() {
    restore();
    return 30;
  }

  Future<void> restore() async {
    final raw = await ref
        .read(secureStorageProvider)
        .read(key: _appLockMinutesKey);
    final value = int.tryParse(raw ?? '');
    if (value != null && _allowedLockMinutes.contains(value)) state = value;
  }

  Future<void> setMinutes(int minutes) async {
    if (!_allowedLockMinutes.contains(minutes)) {
      throw ArgumentError.value(minutes, 'minutes');
    }
    await ref
        .read(secureStorageProvider)
        .write(key: _appLockMinutesKey, value: '$minutes');
    state = minutes;
  }
}

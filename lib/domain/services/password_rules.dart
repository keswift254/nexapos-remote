/// How an account signs in, chosen by whoever sets it (first set-up, Users, support recovery).
enum SignInKind {
  /// Numbers only, [minPinLength] to [maxPinLength] digits: quick to type at the till.
  pin,

  /// At least [minPasswordLength] characters with at least one letter: much harder to work out.
  password;

  String get label => switch (this) {
        SignInKind.pin => 'PIN ($minPinLength–$maxPinLength digits)',
        SignInKind.password => 'Password (letters and numbers)',
      };
}

const minPinLength = 4;
const maxPinLength = 8;
const minPasswordLength = 8;

/// The kind a sign-in already typed is: only digits is a PIN, anything else a password.
SignInKind signInKindOf(String secret) => RegExp(r'^[0-9]+$').hasMatch(secret) ? SignInKind.pin : SignInKind.password;

/// A few of the passwords people pick most, which are tried first when someone works one out. Compared ignoring case.
const _commonPasswords = {
  'password', 'password1', 'password12', 'password123', 'passw0rd', 'p@ssword', 'p@ssw0rd',
  'qwertyui', 'qwerty12', 'qwerty123', 'qwertyuiop', 'asdfghjk', 'zxcvbnm1', 'iloveyou', 'iloveyou1',
  'abcdefgh', 'abcd1234', 'abc12345', 'abc123456', 'a1b2c3d4', 'admin123', 'admin1234', 'administrator',
  'welcome1', 'welcome123', 'letmein1', 'sunshine', 'princess', 'football', 'monkey123', 'master123',
  'changeme', 'nexapos1', 'nexapos12', 'nexapos123', 'cashier1', 'manager1', 'shop1234', 'kenya123', 'nairobi1',
};

/// Why [secret] may not become an account's [kind] of sign-in, or null when it may.
///
/// Every device of a shop keeps a protected copy of each account's sign-in so that people can sign in while the shop is
/// offline; the obvious ones (1234, 0000, "password1", the username) are the first anyone holding a device would try.
/// Applies to new sign-ins only: an existing one keeps working until it is changed.
String? passwordProblem(String secret, {required SignInKind kind, String? username}) {
  switch (kind) {
    case SignInKind.pin:
      if (!RegExp(r'^[0-9]+$').hasMatch(secret) || secret.length < minPinLength || secret.length > maxPinLength) {
        return 'A PIN must be $minPinLength to $maxPinLength digits.';
      }
      if (_isObviousPin(secret)) {
        return 'That PIN is too easy to guess (like 1234 or 0000). Choose another.';
      }
      return null;
    case SignInKind.password:
      if (secret.length < minPasswordLength) {
        return 'A password must be at least $minPasswordLength characters.';
      }
      if (!RegExp(r'[A-Za-z]').hasMatch(secret)) {
        return 'A password needs at least one letter. For numbers only, choose PIN.';
      }
      final lower = secret.toLowerCase();
      if (_commonPasswords.contains(lower)) {
        return 'That password is one of the most common ones. Choose another.';
      }
      final name = username?.trim().toLowerCase() ?? '';
      if (name.isNotEmpty && (lower == name || (name.length >= 4 && lower.contains(name)))) {
        return 'The password cannot contain the username.';
      }
      return null;
  }
}

/// The same digit throughout (0000, 7777), or a straight run up or down (1234, 98765, 0123).
bool _isObviousPin(String pin) {
  final digits = pin.codeUnits.map((c) => c - 48).toList();
  if (digits.every((d) => d == digits.first)) return true;
  bool run(int step) {
    for (var i = 1; i < digits.length; i++) {
      if (digits[i] - digits[i - 1] != step) return false;
    }
    return true;
  }
  return run(1) || run(-1);
}

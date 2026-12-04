import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/services/password_rules.dart';

/// The choice between signing in with a PIN (4-8 digits) or a password, shown above the field where one is set
/// (first set-up, adding or editing a user). The field below follows it: see [signInKeyboard], [signInFormatters] and
/// [signInHelp].
class SignInKindPicker extends StatelessWidget {
  const SignInKindPicker({super.key, required this.value, required this.onChanged});

  final SignInKind value;
  final ValueChanged<SignInKind> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<SignInKind>(
      key: const Key('sign-in-kind'),
      segments: const [
        ButtonSegment(value: SignInKind.pin, icon: Icon(Icons.dialpad), label: Text('PIN')),
        ButtonSegment(value: SignInKind.password, icon: Icon(Icons.password), label: Text('Password')),
      ],
      selected: {value},
      showSelectedIcon: false,
      onSelectionChanged: (chosen) => onChanged(chosen.first),
    );
  }
}

/// The keyboard for the field: a number pad for a PIN, the usual keyboard for a password.
TextInputType? signInKeyboard(SignInKind kind) => kind == SignInKind.pin ? TextInputType.number : null;

/// A PIN field takes digits only, at most [maxPinLength] of them.
List<TextInputFormatter> signInFormatters(SignInKind kind) => kind == SignInKind.pin
    ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(maxPinLength)]
    : const [];

/// The line under the field that says what is accepted.
String signInHelp(SignInKind kind) => kind == SignInKind.pin
    ? '$minPinLength to $maxPinLength digits - not an easy one like 1234 or 0000.'
    : 'At least $minPasswordLength characters, with a letter. Harder to guess than a PIN.';

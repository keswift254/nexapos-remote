import 'dart:convert';

/// Reads one M-Pesa (or bank) SMS and says whether it is a payment the shop RECEIVED, and if so its code, amount, payer and
/// time.
///
/// A line-by-line copy of the shop server's reader (publish-platform app/Services/MpesaSms.php), so a message that reaches
/// a till over the shop's Wi-Fi is read exactly as the server reads the same message: the same payments are kept, the same
/// messages (a balance, money the owner sent or withdrew, airtime, a reversal) are dropped, and the owner's balance is
/// blanked the same way. test/fixtures/mpesa_sms_corpus.json holds thousands of messages with what the PHP reader made of
/// each; test/domain/mpesa_sms_test.dart checks this copy against them, so the two cannot drift apart unnoticed.
///
/// The PHP regular expressions are used as they are. Where PHP and Dart read a pattern differently it is written out here
/// so both mean the same: PHP's `\s` (outside the server's /u + UCP mode) is only the ASCII spaces, while Dart's `\s` also
/// takes Unicode spaces, so the spaces are spelled out ([_ascii] + the ones the server adds). And PHP's `.` (no /s
/// modifier) is anything but a line feed, while Dart's `.` also stops at a carriage return and the Unicode line
/// separators, so the wildcards are written as "anything but a line feed" too.
class MpesaSmsPayment {
  const MpesaSmsPayment({
    required this.code,
    required this.kind,
    required this.amountCents,
    required this.payerName,
    required this.payerPhone,
    required this.accountRef,
    required this.paidAtText,
    required this.message,
  });

  /// The M-Pesa code in capitals ("SJK1ABC2DE").
  final String code;

  /// 'received' (the till's, paybill's, Pochi's or line's own message), 'jumbe' (an M-PESA Jumbe payment alert) or 'bank'
  /// (a bank's message about money paid in through M-Pesa).
  final String kind;

  /// What was paid, in cents; null when it could not be read (the payment is still reported, never guessed).
  final int? amountCents;
  final String? payerName;
  final String? payerPhone;
  final String? accountRef;

  /// When it was paid, as the message writes it ("17/11/26 12:47 PM").
  final String? paidAtText;

  /// The message on one line, with the owner's balance blanked ("Ksh ***"), at most 500 characters.
  final String message;

  Map<String, Object?> toJson() => {
        'code': code,
        'kind': kind,
        'amountCents': amountCents,
        'payerName': payerName,
        'payerPhone': payerPhone,
        'accountRef': accountRef,
        'paidAtText': paidAtText,
        'message': message,
      };
}

/// The ASCII spaces PHP's `\s` means: space, tab, line feed, vertical tab, form feed, carriage return.
const _ascii = r' \t\n\x0B\f\r';

/// What PHP's `\s` means in a pattern with the /u modifier, which also switches Unicode properties on (PCRE2_UCP): the
/// ASCII spaces and every Unicode separator (Zs, Zl, Zp) - the no-break and narrow spaces, U+2000 to U+200A, the line and
/// paragraph separators. The server's reader uses /u only where it tidies the spaces of a message or a sender (and adds
/// U+00A0, U+2007 and U+202F there, which this already holds). Dart's own `\s` would also take U+FEFF, which PHP does not.
const _unicodeSpaces = _ascii + r'\u0020\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000';

class MpesaSms {
  MpesaSms._();

  /// The longest SMS worth reading (a long M-Pesa message is about 3 parts).
  static const maxLength = 1600;

  /// "Ksh60.00", "Ksh 1,500", "Ksh.60", "KES 60.00": the number.
  static const _money = r'(?:Ksh|KES)\.?[' + _ascii + r']*([\d,]+(?:\.\d{1,2})?)';

  /// The labels of a Jumbe alert's parts ("Paid to:", "TILL:", ...), so one part's value stops where the next begins.
  static const _jumbeLabel = r'(?:Amount|Paid[' + _ascii + r']+to|TILL|Till[' + _ascii + r']+(?:No\.?|Number)|Pay[' + _ascii +
      r']?bill(?:[' + _ascii + r']+(?:No\.?|Number))?|Business[' + _ascii + r']+(?:No\.?|Number)|Account(?:[' + _ascii +
      r']+(?:No\.?|Number))?|Acc\.?(?:[' + _ascii + r']+No\.?)?|From|Customer|Payer|JumbeID|Date|Time|Ref(?:erence)?)[' +
      _ascii + r']*:';

  static RegExp _re(String pattern) => RegExp(pattern, caseSensitive: false);

  /// The payment [raw] tells of, or null when it is not a payment the shop received.
  static MpesaSmsPayment? parse(String raw) {
    final text = _oneLine(raw);
    if (text == null) return null;
    // Money the phone's owner paid or sent - including the customer's own Jumbe receipt, whose "Received by:" would
    // otherwise read as a payment received - is never one.
    if (_isPaidOut(text)) return null;
    final code = _head(text);
    if (code == null) return _viaBank(text);
    // A Jumbe alert first: its labelled parts ("Amount:", "From:", "Paid to:") are never in the other messages, and read as
    // an ordinary message it would lose its amount should Safaricom ever put "received" in it.
    final jumbe = _jumbeAlert(code, text);
    if (jumbe != null) return jumbe;
    if (_re(r'\breceived\b').hasMatch(text)) return _received(code, text);
    return null;
  }

  /// Whether an SMS came from a PERSON - a phone number ("+254 712 345 678", "0712345678") or, for an iMessage, an email
  /// address - rather than from M-Pesa or a bank, which send under a name ("MPESA", "Equity Bank") or a short code. Anyone
  /// can type an M-Pesa message and send it to the shop phone from their own line, so such a message is never a payment,
  /// however real it looks.
  static bool fromPerson(String sender) {
    final trimmed = _phpTrim(sender);
    if (trimmed.contains('@')) return true;
    final plain = trimmed.replaceAll(RegExp('[$_unicodeSpaces${r'\-().\/'}]+'), '');
    return RegExp(r'^\+?\d{7,15}$').hasMatch(plain);
  }

  /// The message as one line with plain spaces (they arrive with non-breaking spaces, line breaks and doubled spaces).
  static String? _oneLine(String raw) {
    if (utf8.encode(raw).length > maxLength * 4) return null;
    final text = _phpTrim(raw.replaceAll(RegExp('[$_unicodeSpaces]+'), ' '));
    if (text.isEmpty || text.runes.length > maxLength) return null;
    return text;
  }

  /// The code when the message opens with "<CODE> Confirmed"; null when it is not such a message.
  static String? _head(String text) {
    final head = _re(r'^([A-Za-z0-9]{8,12})[' + _ascii + r']+Confirmed\b').firstMatch(text);
    if (head == null) return null;
    return _realCode(head.group(1)!);
  }

  /// [printed] in capitals when it can be an M-Pesa code: letters AND digits (an ordinary word never passes as one).
  static String? _realCode(String printed) {
    final code = printed.toUpperCase();
    if (!RegExp(r'^[A-Z0-9]{8,12}$').hasMatch(code) || !RegExp('[A-Z]').hasMatch(code) || !RegExp(r'\d').hasMatch(code)) {
      return null;
    }
    return code;
  }

  /// A bank's message about money paid into the shop's bank account through M-Pesa (Co-op Bank, Equity Bank): read only
  /// when it has BOTH an amount received and a reference that can be an M-Pesa code. See MpesaSms::viaBank on the server.
  static MpesaSmsPayment? _viaBank(String text) {
    final s = '[$_ascii]';
    final ref = _re(r'\b(?:M-?PESA' + s + r'+)?Ref(?:erence)?\b\.?' + s + r'*(?:No\.?' + s + r'*)?:?' + s +
            r'*([A-Za-z0-9]{8,12})\b')
        .firstMatch(text);
    if (ref == null) return null;
    final code = _realCode(ref.group(1)!);
    if (code == null) return null;
    final m = _re(r'\breceived' + s + r'+' + _money).firstMatch(text) ??
        _re(_money + s + r'+from' + s + r'+[^\n]{1,120}?' + s + r'+received\b').firstMatch(text);
    if (m == null) return null;
    final amount = _cents(m.group(1)!);

    String? payerName;
    String? payerPhone;
    // "<amount> from <payer> received" (Equity) first, so a name with a full stop ("JOHN K. KAMAU") is read whole
    final who = _re(_money + s + r'+from' + s + r'+([^\n]{1,120}?)' + s + r'+received\b').firstMatch(text) ??
        _re(_money + s + r'+from' + s + r'+([^\n]+?)(?=' + s + r'+for' + s + r'|' + s + r'+on' + s + r'+\d|\.' + s + r'|\.$|$)')
            .firstMatch(text);
    if (who != null) (payerName, payerPhone) = _who(who.group(2)!);

    String? account;
    final acc = _re(r'\bfor' + s + r'+(?:A\/?C\.?' + s + r'*|account' + s + r'*(?:no\.?)?' + s + r'*)?([\d*][\dA-Za-z*\-\/#]{2,39})')
        .firstMatch(text);
    if (acc != null) account = _rtrimDots(acc.group(1)!);

    String? paidAt;
    final at = _re(r'\bon' + s + r'+(\d{1,2}[\/\-.]\d{1,2}[\/\-.]\d{2,4}|\d{4}[\/\-.]\d{1,2}[\/\-.]\d{1,2})(?:' + s + r'+at' + s +
            r'+(\d{1,2}:\d{2}(?::\d{2})?)(?:' + s + r'*([AP]M)\b)?)?')
        .firstMatch(text);
    if (at != null) {
      paidAt = at.group(1)!;
      final time = at.group(2) ?? '';
      if (time.isNotEmpty) {
        final half = at.group(3) ?? '';
        paidAt += ' $time${half.isNotEmpty ? ' ${half.toUpperCase()}' : ''}';
      }
    }

    return MpesaSmsPayment(
      code: code,
      kind: 'bank',
      amountCents: amount,
      payerName: payerName,
      payerPhone: payerPhone,
      accountRef: account,
      paidAtText: paidAt,
      message: _mbSubstr(_withoutBalances(text), 500),
    );
  }

  /// Whether the message is about money the phone's owner paid or sent.
  static bool _isPaidOut(String text) {
    final s = '[$_ascii]';
    return _re(r'\bYou' + s + r'+(?:have' + s + r'+)?(?:sent|paid)\b').hasMatch(text) ||
        _re(r'\bYour' + s + r'+JumbeID\b').hasMatch(text) ||
        _re(r'\bReceived' + s + r'+by' + s + r'*:').hasMatch(text) ||
        _re(_money + s + r'+(?:sent|paid)' + s + r'+to\b').hasMatch(text);
  }

  /// An M-PESA Jumbe payment alert: "Amount:", who paid ("From:"), and where it was paid ("Paid to:" / "TILL:" / ...).
  static MpesaSmsPayment? _jumbeAlert(String code, String text) {
    final s = '[$_ascii]';
    if (!_re(r'\bAmount' + s + r'*:').hasMatch(text) ||
        !_re(r'\b(?:From|Customer|Payer|JumbeID)' + s + r'*:').hasMatch(text) ||
        !_re(r'\b(?:Paid' + s + r'+to|TILL|Till' + s + r'+(?:No\.?|Number)|Pay' + s + r'?bill(?:' + s + r'+(?:No\.?|Number))?|Business' +
                s + r'+(?:No\.?|Number))' + s + r'*:')
            .hasMatch(text)) {
      return null;
    }
    int? amount;
    final money = _re(r'\bAmount' + s + r'*:' + s + r'*' + _money).firstMatch(text);
    if (money != null) amount = _cents(money.group(1)!);

    String? payerName;
    String? payerPhone;
    // (.*?) may be empty: "From:" with nothing after it is no payer, not the next part ("Date: ...").
    final who = _re(r'\b(?:From|Customer|Payer|JumbeID)' + s + r'*:([^\n]*?)(?=' + s + r'+' + _jumbeLabel + r'|\.' + s + r'|\.$|$)')
        .firstMatch(text);
    if (who != null) (payerName, payerPhone) = _who(who.group(1)!);

    String? paidAt;
    const date =
        r'(\d{4}[\-\/.]\d{1,2}[\-\/.]\d{1,2}|\d{1,2}[\-\/.]\d{1,2}[\-\/.]\d{2,4}|\d{1,2}(?:st|nd|rd|th)?[' + _ascii +
            r']+[A-Za-z]{3,9},?[' + _ascii + r']+\d{2,4})';
    final time = r'(\d{1,2}:\d{2}(?::\d{2})?)(?:' + s + r'*([AP]M)\b)?';
    final day = _re(r'\bDate' + s + r'*:' + s + r'*' + date + r'(?:' + s + r'*,?' + s + r'*(?:at' + s + r'+)?' + time + r')?')
        .firstMatch(text);
    if (day != null) {
      var when = day.group(1)!;
      final clock = day.group(2) ?? '';
      if (clock.isNotEmpty) {
        final half = day.group(3) ?? '';
        when += ' $clock${half.isNotEmpty ? ' ${half.toUpperCase()}' : ''}';
      } else {
        final t = _re(r'\bTime' + s + r'*:' + s + r'*' + time).firstMatch(text);
        if (t != null) {
          final half = t.group(2) ?? '';
          when += ' ${t.group(1)!}${half.isNotEmpty ? ' ${half.toUpperCase()}' : ''}';
        }
      }
      paidAt = _mbSubstr(when, 40);
    }

    String? account;
    final acc = _re(r'\b(?:Account(?:' + s + r'+(?:No\.?|Number))?|Acc\.?(?:' + s + r'+No\.?)?)' + s + r'*:' + s +
            r'*([A-Za-z0-9][A-Za-z0-9\-_\/#]{0,39})')
        .firstMatch(text);
    if (acc != null) account = acc.group(1);

    return MpesaSmsPayment(
      code: code,
      kind: 'jumbe',
      amountCents: amount,
      payerName: payerName,
      payerPhone: payerPhone,
      accountRef: account,
      paidAtText: paidAt,
      message: _mbSubstr(_withoutBalances(text), 500),
    );
  }

  /// A message with "received" in it: the till's, paybill's, Pochi's or line's own.
  static MpesaSmsPayment _received(String code, String text) {
    final s = '[$_ascii]';
    int? amount;
    final money = r'Ksh\.?' + s + r'*([\d,]+(?:\.\d{1,2})?)';
    final m = _re(r'\breceived' + s + r'+' + money).firstMatch(text) ??
        _re(money + s + r'+(?:has' + s + r'+been' + s + r'+|was' + s + r'+)?received\b').firstMatch(text);
    if (m != null) amount = _cents(m.group(1)!);

    String? payerName;
    String? payerPhone;
    final who = _re(r'\bfrom' + s + r'+([^\n]+?)(?=' + s + r'+on' + s + r'+\d{1,2}\/\d{1,2}\/\d{2,4}|' + s + r'+Account' + s +
            r'+Number\b|' + s + r'+New' + s + r'|\.' + s + r'|\.$|$)')
        .firstMatch(text);
    if (who != null) (payerName, payerPhone) = _who(who.group(1)!);

    String? paidAt;
    final at = _re(r'\bon' + s + r'+(\d{1,2}\/\d{1,2}\/\d{2,4})' + s + r'+at' + s + r'+(\d{1,2}:\d{2})' + s + r'*([AP]M)\b')
        .firstMatch(text);
    if (at != null) paidAt = '${at.group(1)!} ${at.group(2)!} ${at.group(3)!.toUpperCase()}';

    String? account;
    final acc = _re(r'\bAccount' + s + r'+Number' + s + r'+([A-Za-z0-9][A-Za-z0-9\-_\/#]{0,39})').firstMatch(text);
    if (acc != null) account = acc.group(1);

    return MpesaSmsPayment(
      code: code,
      kind: 'received',
      amountCents: amount,
      payerName: payerName,
      payerPhone: payerPhone,
      accountRef: account,
      paidAtText: paidAt,
      message: _mbSubstr(_withoutBalances(text), 500),
    );
  }

  /// Who paid, as a message writes it ("JOHN DOE 0712345678", "254712345678 JOHN DOE", "NK_74"): the name and the number.
  static (String?, String?) _who(String written) {
    var who = _phpTrim(written, ' \t.,-');
    String? phone;
    final found = RegExp(r'\+?\d[\d*Xx]{8,13}').firstMatch(who);
    if (found != null) {
      phone = found.group(0)!;
      who = _phpTrim(who.replaceAll(phone, ' '), ' \t.,-');
      who = _phpTrim(who.replaceAll(RegExp('[$_ascii]+'), ' '));
    }
    return (who.isEmpty ? null : _mbSubstr(who, 120), phone);
  }

  /// "1,500.5" -> 150050; null when it is not an amount or is absurdly large.
  static int? _cents(String printed) {
    final plain = printed.replaceAll(',', '');
    final m = RegExp(r'^(\d{1,12})(?:\.(\d{1,2}))?$').firstMatch(plain);
    if (m == null) return null;
    return int.parse(m.group(1)!) * 100 + int.parse((m.group(2) ?? '').padRight(2, '0'));
  }

  /// The message with every amount that follows the word "balance" (within its sentence) blanked.
  static String _withoutBalances(String text) {
    final s = '[$_ascii]';
    return text.replaceAllMapped(
      _re(r'\bbalance\b[^.]*?(?:\.\d{1,2}[^.]*?)*(?=\.' + s + r'|\.$|$)'),
      (m) => m.group(0)!.replaceAll(_re(r'Ksh\.?' + s + r'*[\d,]+(?:\.\d{1,2})?'), 'Ksh ***'),
    );
  }

  /// PHP's trim() with its default characters: how the server trims a sender or a message before comparing them.
  static String trimLikeServer(String value) => _phpTrim(value);

  /// PHP's trim(): [chars] off both ends (by default the ones PHP strips: space, tab, line feed, carriage return, NUL and
  /// vertical tab).
  static String _phpTrim(String value, [String chars = ' \t\n\r\x00\x0B']) {
    var start = 0;
    var end = value.length;
    while (start < end && chars.contains(value[start])) {
      start++;
    }
    while (end > start && chars.contains(value[end - 1])) {
      end--;
    }
    return value.substring(start, end);
  }

  /// PHP's rtrim($value, '.').
  static String _rtrimDots(String value) {
    var end = value.length;
    while (end > 0 && value[end - 1] == '.') {
      end--;
    }
    return value.substring(0, end);
  }

  /// PHP's mb_substr($value, 0, $length): the first [length] characters (code points, not UTF-16 units).
  static String _mbSubstr(String value, int length) {
    final runes = value.runes;
    if (runes.length <= length) return value;
    return String.fromCharCodes(runes.take(length));
  }
}

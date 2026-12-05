import 'dart:async';
import 'dart:convert';

import '../../data/payments/payment_inbox_gateway.dart' show normalizeMpesaCode;
import 'mpesa_sms.dart';

/// "Over the shop's Wi-Fi": the shop's payment inbox kept on ONE device of the shop (the PC at the counter, normally).
///
/// The till phone - the phone with the M-Pesa line - passes each SMS to this device over the shop's own network as well as
/// to the shop server, so the tills can check a payment with no internet at all. The rules are the shop server's
/// (publish-platform PaymentInbox.php), kept the same on purpose: the same messages are kept or dropped, a code is used on
/// ONE sale, and every answer has the server's shape and words, so a till handles both the same way.
///
/// A code used here while the internet is down is reported to the shop server later (see [pendingReports]): that is how a
/// till that checks online learns it is used. The server answering that another sale already used it is a CONFLICT, shown
/// to the owner - the one case two inboxes cannot rule out by themselves.
class WifiTillInbox {
  WifiTillInbox({required this.storage, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final WifiTillInboxStorage storage;
  final DateTime Function() _now;

  /// Messages the till phone may pass on in an hour (every message counts, payment or not) - the server's limit.
  static const hourlyLimit = 600;

  /// The longest sender name taken as one - the server's limit.
  static const senderMax = 60;

  /// How long a payment is remembered. The tills list at most the last 72 hours; a payment's code stays "used" for this long.
  static const keepFor = Duration(days: 14);

  final Map<String, _Row> _rows = {};
  final List<({String code, String saleId})> _onlineReleases = [];
  var _nextOrder = 1;
  var _senderSeen = false;
  var _loaded = false;

  /// The change before the next one; made on first use (in the zone the inbox is used from, not the one it was made in).
  Future<void>? _queue;

  DateTime? _windowStart;
  var _windowCount = 0;

  /// When the till phone last passed a message on (any message), and what was made of it; null before the first one since
  /// the app started.
  DateTime? lastMessageAt;
  String? lastMessageReason;

  /// True once the till phone passes on who each SMS came from: a message a person typed and sent is then refused.
  bool get senderCheck => _senderSeen;

  /// One change at a time: the phone, this device's tills and the other tills of the shop all reach the inbox at once.
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = (_queue ?? Future<void>.value()).then((_) async {
      await _load();
      return action();
    });
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The till phone passing a message on

  /// Keeps [text] when it is a payment RECEIVED (see [MpesaSms]); drops anything else unread. [sender]: who the SMS came
  /// from, as the phone saw it. As on the server, the first message that comes with a sender switches the sender check on
  /// for good, and from then on a message without one is refused too.
  ///
  /// reason: recorded | already_have_it | not_a_payment | from_a_person | no_sender. Throws [WifiTillRefusal] (`too_many`)
  /// past [hourlyLimit] messages in an hour, (`too_long`) for a text longer than an SMS can be.
  Future<({bool recorded, String reason})> ingest(String text, {String? sender}) => _locked(() async {
        final now = _now().toUtc();
        final start = _windowStart;
        if (start == null || start.isBefore(now.subtract(const Duration(hours: 1)))) {
          _windowStart = now;
          _windowCount = 1;
        } else {
          _windowCount++;
        }
        lastMessageAt = now;
        lastMessageReason = null;
        if (_windowCount > hourlyLimit) {
          lastMessageReason = 'too_many';
          throw const WifiTillRefusal(429, 'too_many', 'This phone has passed on too many messages in the last hour.');
        }
        if (text.runes.length > MpesaSms.maxLength) {
          lastMessageReason = 'too_long';
          throw const WifiTillRefusal(422, 'too_long', 'That is too long to be an SMS.');
        }

        var who = MpesaSms.trimLikeServer(sender ?? '');
        // A Shortcut that puts the message itself in "sender" has not said who sent it: no sender.
        if (who.runes.length > senderMax || who == MpesaSms.trimLikeServer(text)) who = '';
        if (who.isNotEmpty) {
          if (!_senderSeen) {
            _senderSeen = true;
            await _save();
          }
          if (MpesaSms.fromPerson(who)) return _answer(false, 'from_a_person');
        } else if (_senderSeen) {
          return _answer(false, 'no_sender');
        }

        final payment = MpesaSms.parse(text);
        if (payment == null) return _answer(false, 'not_a_payment');

        final row = _rows[payment.code];
        if (row != null && row.receivedAt != null) return _answer(false, 'already_have_it');
        // A new code, or a code a till used before its message arrived: the message's details are taken.
        final target = row ?? (_rows[payment.code] = _Row(payment.code, _nextOrder++));
        target
          ..amountCents = payment.amountCents
          ..payerName = payment.payerName
          ..payerPhone = payment.payerPhone == null ? null : _firstRunes(payment.payerPhone!, 20)
          ..accountRef = payment.accountRef
          ..paidAtText = payment.paidAtText
          ..message = payment.message
          ..receivedAt = _seconds(now);
        await _save();
        return _answer(true, 'recorded');
      });

  ({bool recorded, String reason}) _answer(bool recorded, String reason) {
    lastMessageReason = reason;
    return (recorded: recorded, reason: reason);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The shop's tills

  /// What arrived, and what was used, in the last [hours] hours - newest first (the server's list, in its shape).
  Future<List<Map<String, dynamic>>> list({int hours = 24}) => _locked(() async {
        final since = _now().toUtc().subtract(Duration(hours: hours.clamp(1, 72)));
        final rows = _rows.values.where((row) {
          final received = row.receivedAt;
          final claimed = row.claimedAt;
          return (received != null && received.isAfter(since)) || (claimed != null && claimed.isAfter(since));
        }).toList()
          ..sort((a, b) {
            final byTime = (b.receivedAt ?? b.claimedAt)!.compareTo((a.receivedAt ?? a.claimedAt)!);
            return byTime != 0 ? byTime : b.order.compareTo(a.order);
          });
        return [for (final row in rows.take(200)) row.view()];
      });

  /// Uses [code] on one sale - the server's rules: the same sale asking again is told yes again, any other sale is refused
  /// (`used`). [requireMessage]: refuse when the message for the code has not arrived (`not_received`); without it the code
  /// is taken on the till's word. [acceptAmount]: the cashier was told the amount differs and goes ahead anyway.
  /// [alreadyOnline]: the till already used the code on the shop server for this sale; this only records it here, so a till
  /// checking over the Wi-Fi sees it used too (and it is never reported to the server again).
  ///
  /// Returns `{confirmed, payment}`; throws [WifiTillRefusal].
  Future<Map<String, dynamic>> claim({
    required String code,
    required String saleId,
    required String saleNumber,
    required int amountCents,
    bool requireMessage = true,
    bool acceptAmount = false,
    bool alreadyOnline = false,
  }) =>
      _locked(() async {
        final normalized = _code(code);
        final number = saleNumber.trim();
        if (!_uuid.hasMatch(saleId) || number.isEmpty || number.runes.length > 60 || amountCents <= 0) {
          throw const WifiTillRefusal(
              422, 'bad_request', 'sale_id, sale_number and amount_cents (a whole number above 0) are required.');
        }
        final now = _seconds(_now().toUtc());
        var row = _rows[normalized];
        if (row == null) {
          if (requireMessage) {
            throw const WifiTillRefusal(404, 'not_received', 'No M-Pesa message with this code has arrived yet.');
          }
          row = _rows[normalized] = _Row(normalized, _nextOrder++);
          row.claim(saleId, number, amountCents, now, online: alreadyOnline ? 'reported' : 'pending');
        } else if (row.saleId != null) {
          if (row.saleId != saleId) {
            throw WifiTillRefusal(409, 'used', 'This M-Pesa code was already used on sale ${row.saleNumber}.', {
              'sale_number': row.saleNumber,
              'used_at': _iso(row.claimedAt),
            });
          }
          // The same sale again (a retry after a lost answer): nothing to change - unless the till now says the shop server
          // has it too.
          if (alreadyOnline && row.online == 'pending') row.online = 'reported';
        } else {
          final seen = row.amountCents;
          if (seen == null && !acceptAmount) {
            throw const WifiTillRefusal(
                409, 'amount_unknown', 'The amount in the M-Pesa message could not be read. Check the message on the phone.');
          }
          if (seen != null && seen != amountCents && !acceptAmount) {
            throw WifiTillRefusal(
                409, 'amount_differs', 'The customer paid a different amount from this sale.', {'amount_cents': seen});
          }
          row.claim(saleId, number, amountCents, now, online: alreadyOnline ? 'reported' : 'pending');
        }
        await _save();
        return {'confirmed': row.receivedAt != null, 'payment': row.view()};
      });

  /// Frees a code a sale had used (the sale was not saved after all). False when that sale does not hold the code.
  Future<bool> release({required String code, required String saleId}) => _locked(() async {
        final row = _rows[_code(code)];
        if (row == null || row.saleId == null || row.saleId != saleId) return false;
        // Already on the shop server too (reported, or used there first): it must be freed there as well.
        if (row.online == 'reported') _onlineReleases.add((code: row.code, saleId: saleId));
        if (row.receivedAt == null) {
          // A code that was only ever typed: with the sale gone there is nothing left to remember.
          _rows.remove(row.code);
        } else {
          row.unclaim();
        }
        await _save();
        return true;
      });

  /// Archives a payment that arrived (no longer suggested at checkout) or, with [archived] false, suggests it again. Null
  /// when there is no message for that code.
  Future<Map<String, dynamic>?> archive({required String code, bool archived = true}) => _locked(() async {
        final row = _rows[_code(code)];
        if (row == null || row.receivedAt == null) return null;
        if (archived) {
          row.archivedAt ??= _seconds(_now().toUtc());
        } else {
          row.archivedAt = null;
        }
        await _save();
        return row.view();
      });

  // ---------------------------------------------------------------------------------------------------------------
  // Telling the shop server

  /// Codes used here that the shop server does not know are used yet, oldest first.
  Future<List<({String code, String saleId, String saleNumber, int amountCents})>> pendingReports() => _locked(() async {
        final rows = _rows.values.where((row) => row.online == 'pending' && row.saleId != null).toList()
          ..sort((a, b) => a.claimedAt!.compareTo(b.claimedAt!));
        return [
          for (final row in rows)
            (code: row.code, saleId: row.saleId!, saleNumber: row.saleNumber!, amountCents: row.claimedAmountCents!),
        ];
      });

  /// The shop server took the report of [code] used on [saleId] ([usedOnSale] null), or said another sale, [usedOnSale],
  /// already used it there: a conflict for the owner to look into. Nothing happens when the code is no longer held by that
  /// sale (released meanwhile).
  Future<void> reported({required String code, required String saleId, String? usedOnSale}) => _locked(() async {
        final row = _rows[code];
        if (row == null || row.saleId != saleId || row.online != 'pending') return;
        if (usedOnSale == null) {
          row.online = 'reported';
        } else {
          row
            ..online = 'conflict'
            ..conflictSaleNumber = usedOnSale;
        }
        await _save();
      });

  /// Codes freed here that the shop server still holds for their sale.
  Future<List<({String code, String saleId})>> pendingReleases() => _locked(() async => List.of(_onlineReleases));

  Future<void> releaseReported({required String code, required String saleId}) => _locked(() async {
        final before = _onlineReleases.length;
        _onlineReleases.removeWhere((release) => release.code == code && release.saleId == saleId);
        if (_onlineReleases.length != before) await _save();
      });

  /// Codes used on a sale here while another sale had already used them on the shop server - newest first.
  Future<List<({String code, String saleNumber, String otherSaleNumber, int? amountCents, DateTime? usedAt})>> conflicts() =>
      _locked(() async {
        final rows = _rows.values.where((row) => row.online == 'conflict' && row.saleId != null).toList()
          ..sort((a, b) => b.claimedAt!.compareTo(a.claimedAt!));
        return [
          for (final row in rows)
            (
              code: row.code,
              saleNumber: row.saleNumber!,
              otherSaleNumber: row.conflictSaleNumber ?? '',
              amountCents: row.claimedAmountCents,
              usedAt: row.claimedAt,
            ),
        ];
      });

  /// How many codes used here wait to be reported to the shop server.
  Future<int> waitingToReport() async => (await pendingReports()).length;

  // ---------------------------------------------------------------------------------------------------------------
  // One request from a till (this device's own, or another device of the shop over the LAN)

  /// [request]: `{op: list|claim|release|archive, ...}`. Answers `{ok: true, ...}`, or `{ok: false, reason, message, ...}`
  /// with the server's reasons and words.
  Future<Map<String, dynamic>> handle(Map<String, dynamic> request) async {
    try {
      switch (request['op']) {
        case 'list':
          final hours = request['hours'];
          return {
            'ok': true,
            'payments': await list(hours: hours is int ? hours : 24),
            'sender_check': senderCheck,
          };
        case 'claim':
          final amount = request['amount_cents'];
          return {
            'ok': true,
            ...await claim(
              code: _string(request['code']),
              saleId: _string(request['sale_id']),
              saleNumber: _string(request['sale_number']),
              amountCents: amount is int ? amount : 0,
              requireMessage: request['require_message'] != false,
              acceptAmount: request['accept_amount'] == true,
              alreadyOnline: request['already_online'] == true,
            ),
          };
        case 'release':
          return {
            'ok': true,
            'released': await release(code: _string(request['code']), saleId: _string(request['sale_id'])),
          };
        case 'archive':
          final payment = await archive(code: _string(request['code']), archived: request['archived'] != false);
          if (payment == null) {
            return {'ok': false, 'reason': 'not_found', 'message': 'The shop has no M-Pesa payment with this code.'};
          }
          return {'ok': true, 'payment': payment};
        default:
          return {'ok': false, 'reason': 'bad_request', 'message': 'This device does not know that request.'};
      }
    } on WifiTillRefusal catch (refused) {
      return {'ok': false, 'reason': refused.reason, 'message': refused.message, ...refused.details};
    }
  }

  // ---------------------------------------------------------------------------------------------------------------

  String _code(String raw) {
    final code = normalizeMpesaCode(raw);
    if (code == null) {
      throw const WifiTillRefusal(422, 'bad_code',
          'That does not look like an M-Pesa code. It is the 10 letters and numbers at the start of the message.');
    }
    return code;
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final String? raw;
    try {
      raw = await storage.read();
    } catch (_) {
      return;
    }
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      _senderSeen = json['sender_seen'] == true;
      for (final item in (json['rows'] as List? ?? const [])) {
        final row = _Row.fromJson((item as Map).cast<String, dynamic>());
        if (row != null) _rows[row.code] = row;
      }
      for (final item in (json['online_releases'] as List? ?? const [])) {
        final map = (item as Map).cast<String, dynamic>();
        final code = map['code'];
        final saleId = map['sale_id'];
        if (code is String && saleId is String) _onlineReleases.add((code: code, saleId: saleId));
      }
      final next = json['next_order'];
      _nextOrder = next is int && next > 0 ? next : 1;
      for (final row in _rows.values) {
        if (row.order >= _nextOrder) _nextOrder = row.order + 1;
      }
    } catch (_) {
      // A file that cannot be read is kept aside by the storage when it is next written over; the inbox starts empty.
      _rows.clear();
      _onlineReleases.clear();
      try {
        await storage.keepUnreadable();
      } catch (_) {}
    }
  }

  Future<void> _save() async {
    final cutoff = _now().toUtc().subtract(keepFor);
    _rows.removeWhere((_, row) {
      if (row.online == 'pending') return false;
      final last = [row.receivedAt, row.claimedAt].whereType<DateTime>().fold<DateTime?>(
            null,
            (latest, time) => latest == null || time.isAfter(latest) ? time : latest,
          );
      return last == null || last.isBefore(cutoff);
    });
    await storage.write(jsonEncode({
      'version': 1,
      'sender_seen': _senderSeen,
      'next_order': _nextOrder,
      'rows': [for (final row in _rows.values) row.toJson()],
      'online_releases': [
        for (final release in _onlineReleases) {'code': release.code, 'sale_id': release.saleId},
      ],
    }));
  }
}

/// Where the inbox is kept: a file next to the app's database on a PC or phone (see wifi_till_inbox_storage_io.dart).
abstract class WifiTillInboxStorage {
  Future<String?> read();

  /// Replaces what is kept with [data] - all of it or nothing (never half a file).
  Future<void> write(String data);

  /// What is kept cannot be read: keep a copy aside before it is written over.
  Future<void> keepUnreadable();
}

/// Kept in memory only (tests, and the web, where no device receives over the Wi-Fi).
class MemoryWifiTillInboxStorage implements WifiTillInboxStorage {
  MemoryWifiTillInboxStorage([this.data]);
  String? data;
  String? unreadable;

  @override
  Future<String?> read() async => data;

  @override
  Future<void> write(String data) async => this.data = data;

  @override
  Future<void> keepUnreadable() async => unreadable = data;
}

/// What the inbox said no to - the server's status, reason and words.
class WifiTillRefusal implements Exception {
  const WifiTillRefusal(this.status, this.reason, this.message, [this.details = const {}]);
  final int status;
  final String reason;
  final String message;
  final Map<String, Object?> details;

  @override
  String toString() => message;
}

final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

String _string(Object? value) => value is String ? value : '';

/// Whole seconds, as the server's database keeps times.
DateTime _seconds(DateTime utc) => DateTime.utc(utc.year, utc.month, utc.day, utc.hour, utc.minute, utc.second);

/// "2026-12-06T10:15:00Z", as the server writes times; null stays null.
String? _iso(DateTime? utc) {
  if (utc == null) return null;
  final text = _seconds(utc).toIso8601String(); // "2026-12-06T10:15:00.000Z"
  return '${text.substring(0, 19)}Z';
}

DateTime? _time(Object? value) => value is String ? DateTime.tryParse(value)?.toUtc() : null;

String _firstRunes(String value, int count) {
  final runes = value.runes.toList();
  return runes.length <= count ? value : String.fromCharCodes(runes.take(count));
}

class _Row {
  _Row(this.code, this.order);

  final String code;

  /// The order rows were added in (the server's row id): the tie-break of the list.
  final int order;

  int? amountCents;
  String? payerName;
  String? payerPhone;
  String? accountRef;
  String? paidAtText;
  String? message;
  DateTime? receivedAt;
  DateTime? archivedAt;

  String? saleId;
  String? saleNumber;
  int? claimedAmountCents;
  DateTime? claimedAt;

  /// none (never used) | pending (used here, the shop server not told yet) | reported (the server has it too) | conflict
  /// (the server said another sale, [conflictSaleNumber], used it first).
  String online = 'none';
  String? conflictSaleNumber;

  void claim(String saleId, String saleNumber, int amountCents, DateTime at, {required String online}) {
    this.saleId = saleId;
    this.saleNumber = saleNumber;
    claimedAmountCents = amountCents;
    claimedAt = at;
    this.online = online;
    conflictSaleNumber = null;
  }

  void unclaim() {
    saleId = null;
    saleNumber = null;
    claimedAmountCents = null;
    claimedAt = null;
    online = 'none';
    conflictSaleNumber = null;
  }

  /// The server's payment shape (PaymentInbox::view), so a till reads both the same way; `via` says where it came from.
  Map<String, dynamic> view() {
    final received = receivedAt != null;
    return {
      'code': code,
      'message_received': received,
      'amount_cents': amountCents,
      'payer_name': payerName,
      'payer_phone': payerPhone,
      'account_ref': accountRef,
      'paid_at_text': paidAtText,
      'message': message,
      'received_at': _iso(receivedAt),
      'phone_label': received ? 'Till phone (Wi-Fi)' : null,
      'archived_at': _iso(archivedAt),
      'used': saleId == null
          ? null
          : {
              'sale_id': saleId,
              'sale_number': saleNumber,
              'amount_cents': claimedAmountCents,
              'at': _iso(claimedAt),
            },
      'via': 'wifi',
    };
  }

  Map<String, dynamic> toJson() => {
        'code': code,
        'order': order,
        'amount_cents': amountCents,
        'payer_name': payerName,
        'payer_phone': payerPhone,
        'account_ref': accountRef,
        'paid_at_text': paidAtText,
        'message': message,
        'received_at': _iso(receivedAt),
        'archived_at': _iso(archivedAt),
        'sale_id': saleId,
        'sale_number': saleNumber,
        'claimed_amount_cents': claimedAmountCents,
        'claimed_at': _iso(claimedAt),
        'online': online,
        'conflict_sale_number': conflictSaleNumber,
      };

  static _Row? fromJson(Map<String, dynamic> json) {
    final code = json['code'];
    final order = json['order'];
    if (code is! String || normalizeMpesaCode(code) != code || order is! int) return null;
    final row = _Row(code, order)
      ..amountCents = json['amount_cents'] is int ? json['amount_cents'] as int : null
      ..payerName = json['payer_name'] as String?
      ..payerPhone = json['payer_phone'] as String?
      ..accountRef = json['account_ref'] as String?
      ..paidAtText = json['paid_at_text'] as String?
      ..message = json['message'] as String?
      ..receivedAt = _time(json['received_at'])
      ..archivedAt = _time(json['archived_at']);
    final saleId = json['sale_id'];
    final saleNumber = json['sale_number'];
    final claimedAmount = json['claimed_amount_cents'];
    final claimedAt = _time(json['claimed_at']);
    if (saleId is String && saleNumber is String && claimedAmount is int && claimedAt != null) {
      final online = json['online'];
      row
        ..claim(saleId, saleNumber, claimedAmount, claimedAt,
            online: const ['pending', 'reported', 'conflict'].contains(online) ? online as String : 'pending')
        ..conflictSaleNumber = json['conflict_sale_number'] as String?;
    }
    // A row with neither a message nor a sale means nothing (a code typed and then freed).
    if (row.receivedAt == null && row.saleId == null) return null;
    return row;
  }
}

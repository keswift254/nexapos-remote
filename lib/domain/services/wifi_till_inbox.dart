import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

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
///
/// Made-up messages. Whoever has this device's key could send it a payment message nobody paid. The till phone passes
/// every message to the shop server too, with ANOTHER key, so the server is the witness: once online, each message that
/// came here is looked for on the server (see [compareWithServer]). One the server never gets, or has with another amount,
/// is FLAGGED for the owner (see [checks]), as is a message that came from another device or program than the till phone's
/// usual one, and a second message with the same code but another amount. While the shop server is getting the till
/// phone's messages, a till that can reach the server is refused a code only this device has (see [claim]).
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

  /// A message the shop server was first asked about within this long after it came here came while this device could
  /// reach the server (the reporter asks every 20 seconds) - so the till phone could too.
  static const cameOnlineWithin = Duration(minutes: 3);

  /// How long the till phone has to pass such a message on to the shop server as well, before its absence there is flagged.
  /// (The Android app tries again after 30 seconds, 1, 2, 4, 8 and 16 minutes.)
  static const serverGrace = Duration(minutes: 30);

  /// The longest a message that came while the internet was down is waited for on the shop server. The Android app keeps
  /// trying with ever longer waits (up to 5 hours apart); an iPhone Shortcut does not try again.
  static const longestWait = Duration(hours: 6);

  /// The shop server counts as getting the till phone's messages for this long after it last confirmed one; only then is a
  /// message it never got flagged, or refused at checkout. (A shop whose till phone passes messages to this device only has
  /// no witness, and nothing is flagged for it.)
  static const witnessFor = Duration(hours: 72);

  /// The way a message came is learnt as the till phone's own only when it reached this device and the shop server within
  /// this long of each other (a copy of a real message sent later teaches nothing).
  static const learnWithin = Duration(minutes: 15);

  /// The ways of the till phone kept (the newest).
  static const maxUsualSources = 8;

  final Map<String, _Row> _rows = {};
  final List<({String code, String saleId})> _onlineReleases = [];
  final List<({WifiTillSource source, DateTime at})> _usual = [];
  DateTime? _serverConfirmedAt;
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

  /// How many payments the owner should check (see [checks]); kept up to date with every change, 0 until the inbox is first
  /// used.
  final ValueNotifier<int> toCheck = ValueNotifier(0);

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
  /// for good, and from then on a message without one is refused too. [source]: how it came (see [WifiTillSource]).
  ///
  /// reason: recorded | already_have_it | not_a_payment | from_a_person | no_sender. Throws [WifiTillRefusal] (`too_many`)
  /// past [hourlyLimit] messages in an hour, (`too_long`) for a text longer than an SMS can be. A second message with a
  /// code already here changes nothing either, but one for ANOTHER amount is flagged for the owner.
  Future<({bool recorded, String reason})> ingest(String text, {String? sender, WifiTillSource? source}) => _locked(() async {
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
        if (row != null && row.receivedAt != null) {
          // The same message twice (a Shortcut that ran twice), or another message about the same payment (an M-Pesa
          // alert and a bank's): the same amount. Another amount is no message about this payment - the first is kept, as
          // on the server, and the owner is told.
          final first = row.amountCents;
          final again = payment.amountCents;
          if (first != null && again != null && first != again && row.second == null) {
            row.second = (amountCents: again, receivedAt: _seconds(now), source: source);
            await _save();
          }
          return _answer(false, 'already_have_it');
        }
        // A new code, or a code a till used before its message arrived: the message's details are taken.
        final target = row ?? (_rows[payment.code] = _Row(payment.code, _nextOrder++));
        target
          ..amountCents = payment.amountCents
          ..payerName = payment.payerName
          ..payerPhone = payment.payerPhone == null ? null : _firstRunes(payment.payerPhone!, 20)
          ..accountRef = payment.accountRef
          ..paidAtText = payment.paidAtText
          ..message = payment.message
          ..receivedAt = _seconds(now)
          ..source = source;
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
        return [for (final row in rows.take(200)) row.view(_openFlagsOf(row))];
      });

  /// Uses [code] on one sale - the server's rules: the same sale asking again is told yes again, any other sale is refused
  /// (`used`). [requireMessage]: refuse when the message for the code has not arrived (`not_received`); without it the code
  /// is taken on the till's word. [acceptAmount]: the cashier was told the amount differs and goes ahead anyway.
  /// [alreadyOnline]: the till already used the code on the shop server for this sale; this only records it here, so a till
  /// checking over the Wi-Fi sees it used too (and it is never reported to the server again).
  ///
  /// [serverNotReceived]: the till asked the shop server first, and the server has no message for the code. While the
  /// server is getting the till phone's messages (it confirmed one in the last [witnessFor]), a message only this device has
  /// may be made up: refused (`not_on_server`) - the till asks the server again, and the server decides.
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
    bool serverNotReceived = false,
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
          if (serverNotReceived && row.receivedAt != null && row.check != 'confirmed' && _serverIsWitness(now)) {
            throw const WifiTillRefusal(409, 'not_on_server',
                'The till phone\'s message for this code reached this device over the Wi-Fi, but not the shop server.');
          }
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
        return {'confirmed': row.receivedAt != null, 'payment': row.view(_openFlagsOf(row))};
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
        return row.view(_openFlagsOf(row));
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
  // Made-up messages: the shop server as the witness

  /// Whether the shop server should be asked about the messages that came here (see [compareWithServer]): null when there
  /// is nothing to ask about; else how many hours back its list must go, and whether a message came lately ([soon]: worth
  /// asking within seconds, so a message that came while the server could be reached is known as one).
  Future<({int hours, bool soon})?> serverCheckNeeded() => _locked(() async {
        final now = _now().toUtc();
        final since = now.subtract(witnessFor);
        DateTime? oldest;
        var soon = false;
        for (final row in _rows.values) {
          final received = row.receivedAt;
          if (received == null || !row.awaitsServer || !received.isAfter(since)) continue;
          if (oldest == null || received.isBefore(oldest)) oldest = received;
          if (row.serverLookAt == null && now.difference(received) < const Duration(minutes: 10)) soon = true;
        }
        if (oldest == null) return null;
        final hours = (now.difference(oldest).inMinutes / 60).ceil() + 1;
        return (hours: hours.clamp(1, 72), soon: soon);
      });

  /// What the shop server says about the messages that came here. [payments]: the server's payments - its list (newest
  /// first, at most 200: [full] when it sent that many, so older ones may be missing from it), or with [partial] just one
  /// the server sent back (then a code not in [payments] is not taken as missing).
  ///
  /// A message the server has too, for the same amount, is confirmed; for another amount it is flagged
  /// ([WifiTillFlag.differsOnServer]). One the server does not have is flagged ([WifiTillFlag.notOnServer]) once the till
  /// phone has had time enough to pass it on there: [serverGrace] when it came while the server could be reached, else as
  /// long again as the server could not be reached (between [serverGrace] and [longestWait]) - and only while the server
  /// is getting the till phone's messages at all. A flagged message the server gets after all is confirmed then.
  Future<void> compareWithServer(List<WifiTillServerPayment> payments, {bool full = false, bool partial = false}) =>
      _locked(() async {
        final now = _now().toUtc();
        final byCode = {for (final payment in payments) payment.code: payment};
        var changed = false;
        final waiting = [
          for (final row in _rows.values)
            if (row.receivedAt != null && row.awaitsServer) row,
        ];
        for (final row in waiting) {
          final server = byCode[row.code];
          if (server == null || !server.messageReceived) continue;
          final here = row.amountCents;
          final there = server.amountCents;
          if (here != null && there != null && here != there) {
            row
              ..check = 'differs'
              ..serverAmountCents = there;
          } else {
            row.check = 'confirmed';
            _serverConfirmedAt = now;
            final serverAt = server.at;
            if (serverAt != null && serverAt.difference(row.receivedAt!).abs() <= learnWithin) _learn(row.source, now);
          }
          changed = true;
        }
        if (!partial) {
          DateTime? oldest;
          if (full) {
            for (final payment in payments) {
              final at = payment.at;
              if (at != null && (oldest == null || at.isBefore(oldest))) oldest = at;
            }
          }
          final witness = _serverIsWitness(now);
          for (final row in waiting) {
            if (!row.awaitsServer) continue;
            final server = byCode[row.code];
            if (server != null && server.messageReceived) continue;
            // Older than what a full list reaches: it may be there all the same.
            if (full && (oldest == null || row.receivedAt!.isBefore(oldest.add(const Duration(hours: 1))))) continue;
            if (row.serverLookAt == null) {
              row.serverLookAt = _seconds(now);
              changed = true;
            }
            if (row.check == 'unchecked' && witness && !now.isBefore(_missingAfter(row))) {
              row.check = 'missing';
              changed = true;
            }
          }
        }
        if (changed) await _save();
      });

  /// Whether the shop server is getting the till phone's messages (it confirmed one in the last [witnessFor]).
  bool _serverIsWitness(DateTime now) {
    final confirmed = _serverConfirmedAt;
    return confirmed != null && now.difference(confirmed) <= witnessFor;
  }

  /// When a message the shop server does not have is flagged (see [compareWithServer]).
  DateTime _missingAfter(_Row row) {
    final received = row.receivedAt!;
    final late = row.serverLookAt!.difference(received);
    if (late <= cameOnlineWithin) return received.add(serverGrace);
    var wait = late + const Duration(minutes: 10);
    if (wait < serverGrace) wait = serverGrace;
    if (wait > longestWait) wait = longestWait;
    return row.serverLookAt!.add(wait);
  }

  /// The way [source] came is the till phone's own (a message that came that way, the shop server got too).
  void _learn(WifiTillSource? source, DateTime now) {
    if (source == null) return;
    _usual
      ..removeWhere((usual) => usual.source.same(source))
      ..insert(0, (source: source, at: _seconds(now)));
    if (_usual.length > maxUsualSources) _usual.removeRange(maxUsualSources, _usual.length);
  }

  /// What is wrong with [row], newest kind first; empty when nothing is.
  List<String> _flagsOf(_Row row) {
    if (row.receivedAt == null) return const [];
    final source = row.source;
    return [
      if (row.check == 'differs') WifiTillFlag.differsOnServer,
      if (row.second != null) WifiTillFlag.secondMessage,
      if (row.check == 'missing') WifiTillFlag.notOnServer,
      if (row.check != 'confirmed' && source != null && _usual.isNotEmpty && !_usual.any((usual) => usual.source.same(source)))
        WifiTillFlag.otherDevice,
    ];
  }

  /// [row]'s flags the owner has not marked as checked.
  List<String> _openFlagsOf(_Row row) => [
        for (final flag in _flagsOf(row))
          if (!row.checkedFlags.contains(flag)) flag,
      ];

  /// The payments the owner should check, newest first, and how far the shop server can be a witness.
  Future<WifiTillChecks> checks() => _locked(() async {
        final now = _now().toUtc();
        final rows = _rows.values.where((row) => _openFlagsOf(row).isNotEmpty).toList()
          ..sort((a, b) => b.receivedAt!.compareTo(a.receivedAt!));
        final judged = _rows.values
            .where((row) => row.receivedAt != null && const ['confirmed', 'differs', 'missing'].contains(row.check))
            .toList()
          ..sort((a, b) => b.receivedAt!.compareTo(a.receivedAt!));
        var missingInARow = 0;
        for (final row in judged) {
          if (row.check != 'missing') break;
          missingInARow++;
        }
        return WifiTillChecks(
          toCheck: [
            for (final row in rows)
              WifiTillCheck(
                code: row.code,
                flags: _openFlagsOf(row),
                amountCents: row.amountCents,
                payerName: row.payerName ?? '',
                receivedAt: row.receivedAt!,
                usedOnSale: row.saleNumber,
                source: row.source,
                usualSources: [for (final usual in _usual) usual.source],
                serverAmountCents: row.serverAmountCents,
                secondAmountCents: row.second?.amountCents,
                secondSource: row.second?.source,
                cameWhileOnline: row.serverLookAt != null && row.serverLookAt!.difference(row.receivedAt!) <= cameOnlineWithin,
              ),
          ],
          serverConfirmedAt: _serverConfirmedAt,
          notOnServerInARow: missingInARow,
          serverNeverConfirmed: _serverConfirmedAt == null &&
              _rows.values.any((row) =>
                  row.receivedAt != null && row.serverLookAt != null && now.difference(row.receivedAt!) >= serverGrace),
        );
      });

  /// The owner looked at the payments [codes] (found them in the till phone's messages, say): their flags no longer show.
  /// A NEW flag for one of them shows again.
  Future<void> markChecked(List<String> codes) => _locked(() async {
        var changed = false;
        for (final code in codes) {
          final row = _rows[code];
          if (row == null) continue;
          for (final flag in _flagsOf(row)) {
            if (!row.checkedFlags.contains(flag)) {
              row.checkedFlags.add(flag);
              changed = true;
            }
          }
        }
        if (changed) await _save();
      });

  /// Reads what is kept (once) and brings [toCheck] up to date.
  Future<void> refreshToCheck() => _locked(() async => _countToCheck());

  void _countToCheck() {
    final count = _rows.values.where((row) => _openFlagsOf(row).isNotEmpty).length;
    if (toCheck.value != count) toCheck.value = count;
  }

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
              serverNotReceived: request['server_not_received'] == true,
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
      _serverConfirmedAt = _time(json['server_confirmed_at']);
      for (final item in (json['usual_sources'] as List? ?? const [])) {
        if (item is! Map) continue;
        final source = WifiTillSource.fromJson(item['source']);
        final at = _time(item['at']);
        if (source != null && at != null && _usual.length < maxUsualSources) _usual.add((source: source, at: at));
      }
    } catch (_) {
      // A file that cannot be read is kept aside by the storage when it is next written over; the inbox starts empty.
      _rows.clear();
      _onlineReleases.clear();
      _usual.clear();
      _serverConfirmedAt = null;
      try {
        await storage.keepUnreadable();
      } catch (_) {}
    }
    _countToCheck();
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
    final confirmed = _serverConfirmedAt;
    await storage.write(jsonEncode({
      'version': 1,
      'sender_seen': _senderSeen,
      'next_order': _nextOrder,
      'rows': [for (final row in _rows.values) row.toJson()],
      'online_releases': [
        for (final release in _onlineReleases) {'code': release.code, 'sale_id': release.saleId},
      ],
      // Since 2.1.4; an older app reading the file leaves them out.
      if (confirmed != null) 'server_confirmed_at': _iso(confirmed),
      if (_usual.isNotEmpty)
        'usual_sources': [
          for (final usual in _usual) {'source': usual.source.toJson(), 'at': _iso(usual.at)},
        ],
    }));
    _countToCheck();
  }
}

/// What is wrong with a payment that came over the Wi-Fi (see WifiTillInbox): the owner should look for it in the till
/// phone's own M-Pesa messages.
abstract final class WifiTillFlag {
  /// The shop server has the till phone's message for this code with ANOTHER amount.
  static const differsOnServer = 'differs_on_server';

  /// A second message with this code came, for another amount.
  static const secondMessage = 'second_message';

  /// The till phone never passed this message on to the shop server, although it had time to.
  static const notOnServer = 'not_on_server';

  /// It came from another device or program than the till phone's messages the shop server confirmed.
  static const otherDevice = 'other_device';
}

/// A [WifiTillFlag] in a few words, for a list of payments.
String wifiTillFlagInShort(String flag) => switch (flag) {
      WifiTillFlag.differsOnServer => 'the shop server has it for another amount',
      WifiTillFlag.secondMessage => 'a second message gave another amount',
      WifiTillFlag.notOnServer => 'the shop server never got it',
      WifiTillFlag.otherDevice => "not sent the till phone's usual way",
      _ => flag,
    };

/// How a message reached this device - what the till phone's own messages are told apart by.
class WifiTillSource {
  const WifiTillSource({required this.kind, this.agent = '', this.address = ''});

  /// `app`: signed with the key (the NexaPOS app on an Android phone); `key`: the key itself sent along (an iPhone
  /// Shortcut, or any other program that has the key).
  final String kind;

  /// The kind of program that sent it, from its User-Agent (see wifiTillAgent): '' when it gave none (the Android app).
  final String agent;

  /// Its address on the shop's network.
  final String address;

  bool sameProgram(WifiTillSource other) => kind == other.kind && agent == other.agent;

  bool same(WifiTillSource other) => sameProgram(other) && address == other.address;

  /// The program, in words: "an iPhone Shortcut", "the NexaPOS app".
  String get programInWords {
    if (kind == 'app') return agent.isEmpty ? 'the NexaPOS app' : 'a program ($agent) that signs with the key';
    if (agent == 'iPhone') return 'an iPhone Shortcut';
    return agent.isEmpty ? 'a program that sends the key' : '$agent, sending the key';
  }

  /// "an iPhone Shortcut at 192.168.1.23".
  String get inWords => address.isEmpty ? programInWords : '$programInWords at $address';

  Map<String, dynamic> toJson() => {'kind': kind, 'agent': agent, 'address': address};

  static WifiTillSource? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = json['kind'];
    final agent = json['agent'];
    final address = json['address'];
    if (kind is! String || kind.isEmpty) return null;
    return WifiTillSource(kind: kind, agent: agent is String ? agent : '', address: address is String ? address : '');
  }

  @override
  bool operator ==(Object other) => other is WifiTillSource && same(other);

  @override
  int get hashCode => Object.hash(kind, agent, address);

  @override
  String toString() => inWords;
}

/// One of the shop server's payments, as the witness check reads it: [at] is when the server got its message (or, with no
/// message, when a sale used the code there) - what its list is ordered by.
typedef WifiTillServerPayment = ({String code, bool messageReceived, int? amountCents, DateTime? at});

/// A payment that came over the Wi-Fi which the owner should check (see WifiTillInbox.checks).
class WifiTillCheck {
  const WifiTillCheck({
    required this.code,
    required this.flags,
    required this.amountCents,
    required this.payerName,
    required this.receivedAt,
    this.usedOnSale,
    this.source,
    this.usualSources = const [],
    this.serverAmountCents,
    this.secondAmountCents,
    this.secondSource,
    this.cameWhileOnline = false,
  });

  final String code;

  /// [WifiTillFlag]s, not yet marked as checked.
  final List<String> flags;
  final int? amountCents;
  final String payerName;
  final DateTime receivedAt;

  /// The sale it was used on, if it was.
  final String? usedOnSale;

  /// How it came; null for a message kept before 2.1.4.
  final WifiTillSource? source;

  /// How the till phone's messages the shop server confirmed came.
  final List<WifiTillSource> usualSources;

  /// For [WifiTillFlag.differsOnServer]: the amount in the shop server's message.
  final int? serverAmountCents;

  /// For [WifiTillFlag.secondMessage]: the amount the second message said, and how it came.
  final int? secondAmountCents;
  final WifiTillSource? secondSource;

  /// For [WifiTillFlag.notOnServer]: it came while this device could reach the shop server (so the till phone could too).
  final bool cameWhileOnline;
}

class WifiTillChecks {
  const WifiTillChecks({
    required this.toCheck,
    this.serverConfirmedAt,
    this.notOnServerInARow = 0,
    this.serverNeverConfirmed = false,
  });

  final List<WifiTillCheck> toCheck;

  /// When the shop server last confirmed a message that came here; null when it never has.
  final DateTime? serverConfirmedAt;

  /// How many of the newest messages the shop server was asked about it never got, one after the other: from 3 on, the till
  /// phone has likely stopped passing its messages on to the server (or the shop was offline a while).
  final int notOnServerInARow;

  /// The shop server has never had a message that came here: it cannot be the witness (the till phone does not pass its
  /// messages on to it), so nothing that came over the Wi-Fi can be checked.
  final bool serverNeverConfirmed;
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

  /// How its message came (null before 2.1.4, and for a code only used, with no message).
  WifiTillSource? source;

  /// What the shop server says of its message: unchecked (not asked yet, or it does not have it yet) | confirmed (it has
  /// it, for the same amount) | differs (it has it for another amount: [serverAmountCents]) | missing (it never got it).
  String check = 'unchecked';

  /// When the shop server was first asked and did not have its message.
  DateTime? serverLookAt;
  int? serverAmountCents;

  /// A second message with this code, for another amount.
  ({int amountCents, DateTime receivedAt, WifiTillSource? source})? second;

  /// The flags the owner marked as checked.
  final List<String> checkedFlags = [];

  /// Its message is still to be looked for on the shop server (confirmed and differs are for good).
  bool get awaitsServer => check == 'unchecked' || check == 'missing';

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

  /// The server's payment shape (PaymentInbox::view), so a till reads both the same way; `via` says where it came from, and
  /// `flags` ([WifiTillFlag]s the owner has not checked yet) what is wrong with it, when anything is.
  Map<String, dynamic> view([List<String> flags = const []]) {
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
      if (flags.isNotEmpty) 'flags': flags,
    };
  }

  Map<String, dynamic> toJson() {
    final second = this.second;
    return {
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
      // Since 2.1.4, only when there is something to keep; an older app reading the file leaves them out.
      if (source != null) 'source': source!.toJson(),
      if (check != 'unchecked') 'check': check,
      if (serverLookAt != null) 'server_look_at': _iso(serverLookAt),
      if (serverAmountCents != null) 'server_amount_cents': serverAmountCents,
      if (second != null)
        'second': {
          'amount_cents': second.amountCents,
          'received_at': _iso(second.receivedAt),
          if (second.source != null) 'source': second.source!.toJson(),
        },
      if (checkedFlags.isNotEmpty) 'checked_flags': checkedFlags,
    };
  }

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

    row.source = WifiTillSource.fromJson(json['source']);
    final check = json['check'];
    if (const ['confirmed', 'differs', 'missing'].contains(check)) row.check = check as String;
    row.serverLookAt = _time(json['server_look_at']);
    final serverAmount = json['server_amount_cents'];
    row.serverAmountCents = serverAmount is int ? serverAmount : null;
    final second = json['second'];
    if (second is Map) {
      final amount = second['amount_cents'];
      final at = _time(second['received_at']);
      if (amount is int && at != null) {
        row.second = (amountCents: amount, receivedAt: at, source: WifiTillSource.fromJson(second['source']));
      }
    }
    final checked = json['checked_flags'];
    if (checked is List) row.checkedFlags.addAll(checked.whereType<String>());
    // A 'missing' kept without the time it was first looked for cannot be timed again: looked for again from now.
    if (row.check == 'missing' && row.serverLookAt == null) row.check = 'unchecked';
    return row;
  }
}

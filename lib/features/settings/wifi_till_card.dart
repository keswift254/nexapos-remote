import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/utils/money.dart';
import '../../domain/services/lan_sync_service.dart';
import '../../domain/services/sensitive_action_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/wifi_till_inbox.dart';
import '../../domain/services/wifi_till_listener.dart';

/// Settings > M-Pesa Till Phone, "Over the shop's Wi-Fi" (administrators, PC and phone app): THIS device receives the till
/// phone's M-Pesa messages itself, on the shop's network, so the tills can check payments with no internet. Turning it on,
/// showing the setup code (it holds the key) and making a new key need the administrator's password. "Payments to check"
/// lists the messages that may be made up (see WifiTillInbox.checks), for the owner to look for on the till phone.
class WifiTillCard extends ConsumerStatefulWidget {
  const WifiTillCard({super.key, this.refreshEvery = const Duration(seconds: 5)});

  final Duration refreshEvery;

  @override
  ConsumerState<WifiTillCard> createState() => _WifiTillCardState();
}

class _WifiTillCardState extends ConsumerState<WifiTillCard> {
  static final _time = DateFormat('d MMM, h:mm:ss a');

  List<WifiTillAddress>? _addresses;
  String? _address;
  bool _showSetup = false;
  bool _busy = false;
  int _waiting = 0;
  List<({String code, String saleNumber, String otherSaleNumber, int? amountCents, DateTime? usedAt})> _conflicts = const [];
  WifiTillChecks? _checks;
  Timer? _timer;

  /// Kept from initState: dispose must not use ref.
  late final WifiTillListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = ref.read(wifiTillListenerProvider);
    _listener.addListener(_changed);
    _refresh();
    _timer = Timer.periodic(widget.refreshEvery, (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _listener.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    try {
      final addresses = await _listener.addresses();
      var waiting = 0;
      var conflicts = _conflicts;
      var checks = _checks;
      if (_listener.enabled || await _listener.inboxInUse()) {
        waiting = await _listener.inbox.waitingToReport();
        conflicts = await _listener.inbox.conflicts();
        checks = await _listener.inbox.checks();
      }
      if (!mounted) return;
      setState(() {
        _addresses = addresses;
        if (_address == null || !addresses.any((a) => a.address == _address)) {
          _address = addresses.isEmpty ? null : addresses.first.address;
        }
        _waiting = waiting;
        _conflicts = conflicts;
        _checks = checks;
      });
    } catch (_) {
      // Shown again on the next refresh.
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Asks for the administrator's own password and checks it on this device. True when it is right.
  Future<bool> _passwordOk(String title, String action) async {
    final user = ref.read(sessionProvider);
    if (user == null) return false;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordDialog(title: title, action: action),
    );
    if (password == null || !mounted) return false;
    try {
      await ref.read(sensitiveActionProvider).verifyPassword(user.username, password);
      return true;
    } on StateError catch (e) {
      _say(e.message);
      return false;
    } catch (_) {
      _say('Your password could not be checked. Try again.');
      return false;
    }
  }

  Future<void> _turnOn() async {
    final other = ref.read(lanSyncServiceProvider).tillPeer;
    if (other != null) {
      _say('Another device of the shop (${other.address}) already receives the M-Pesa messages over the Wi-Fi. Turn it '
          'off there first.');
      return;
    }
    if (!await _passwordOk('Receive M-Pesa messages on this device', 'Turn on')) return;
    setState(() => _busy = true);
    try {
      await _listener.enable();
      if (mounted && _listener.listening) setState(() => _showSetup = true);
    } catch (_) {
      _say('It could not be turned on. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    unawaited(_refresh());
  }

  Future<void> _turnOff() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop receiving here?'),
        content: const Text(
          'The till phone\'s messages will no longer reach this device over the Wi-Fi, so with no internet the tills cannot '
          'check M-Pesa payments. The phone keeps passing them on to the shop server as before.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('wifi-till-off-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Stop receiving'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() {
      _busy = true;
      _showSetup = false;
    });
    try {
      await _listener.disable();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setUpPhone() async {
    if (_showSetup) {
      setState(() => _showSetup = false);
      return;
    }
    if (!await _passwordOk('Show the setup code', 'Show')) return;
    if (mounted) setState(() => _showSetup = true);
  }

  Future<void> _newKey() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Make a new key?'),
        content: const Text(
          'The till phone\'s present key stops working at once, so its messages no longer reach this device until you set '
          'it up again with the new one. Do this if the key may have been seen by someone it should not be.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    if (!await _passwordOk('Make a new key', 'Make it')) return;
    await _listener.replaceKey();
    if (mounted) setState(() => _showSetup = true);
  }

  /// The owner found [items] in the till phone's M-Pesa messages: they no longer show (asked first).
  Future<void> _markChecked(List<WifiTillCheck> items) async {
    final one = items.length == 1;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(one ? 'Checked ${items.single.code}?' : 'Mark all ${items.length} as checked?'),
        content: Text(
          'Only if you found ${one ? 'this payment' : 'each of these payments'} in the till phone\'s M-Pesa messages, for '
          'the same amount. ${one ? 'It' : 'They'} will no longer show here.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('wifi-till-checked-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Checked'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    try {
      await _listener.inbox.markChecked([for (final item in items) item.code]);
    } catch (_) {
      _say('It could not be saved. Try again.');
    }
    await _refresh();
  }

  static String _money(int? cents) => cents == null ? 'an amount that could not be read' : Money(cents).format();

  /// Why [check] may be made up, one sentence per flag.
  static String _flagInWords(WifiTillCheck check, String flag) {
    switch (flag) {
      case WifiTillFlag.differsOnServer:
        return 'The shop server\'s message for this code says ${_money(check.serverAmountCents)}, not '
            '${_money(check.amountCents)}.';
      case WifiTillFlag.secondMessage:
        final second = check.secondSource;
        final from = second != null && second != check.source ? ' from ${second.inWords}' : '';
        return 'A second message with this code came$from, saying ${_money(check.secondAmountCents)}.';
      case WifiTillFlag.notOnServer:
        return check.cameWhileOnline
            ? 'The till phone never passed this message on to the shop server, although the internet was working when it '
                'came.'
            : 'The till phone has not passed this message on to the shop server. The internet was down when it came: an '
                'iPhone\'s Shortcut does not try again, so this can happen to a real payment too.';
      case WifiTillFlag.otherDevice:
        final source = check.source;
        final usual = check.usualSources;
        if (source == null || usual.isEmpty) return 'It did not come the way the till phone sends its messages.';
        if (!usual.any(source.sameProgram)) {
          return 'It was sent by ${source.programInWords}, not the way the till phone sends its messages '
              '(${usual.first.programInWords}).';
        }
        final addresses = {for (final u in usual) if (u.sameProgram(source)) u.address}.join(' or ');
        return 'It came from another address on the network (${source.address}) than the till phone\'s ($addresses).';
      default:
        return flag;
    }
  }

  List<Widget> _checksSection(ThemeData theme, WifiTillChecks checks) {
    final items = checks.toCheck;
    final small = theme.textTheme.bodySmall;
    return [
      if (checks.serverNeverConfirmed)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'The shop server has not got any of the till phone\'s messages that came here, so they cannot be checked '
            'against it. Set the till phone up to pass its messages on to the shop server too.',
            key: const Key('wifi-till-no-witness'),
            style: small,
          ),
        ),
      if (checks.notOnServerInARow >= 3)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'The shop server has not got the till phone\'s last ${checks.notOnServerInARow} messages. If the till phone no '
            'longer passes its messages on to the shop server, set that up again: until then every payment that comes over '
            'the Wi-Fi shows below.',
            key: const Key('wifi-till-witness-gone'),
            style: small,
          ),
        ),
      if (items.isNotEmpty)
        Container(
          key: const Key('wifi-till-checks'),
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: theme.colorScheme.errorContainer, borderRadius: BorderRadius.circular(12)),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: theme.colorScheme.onErrorContainer),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Payments to check (${items.length})',
                  style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onErrorContainer),
                ),
                const SizedBox(height: 4),
                const Text(
                  'These came over the shop\'s Wi-Fi and may be made up: anyone who has this device\'s key can send it a '
                  'payment message. Look for each one in the till phone\'s M-Pesa messages.',
                ),
                for (final item in items) ...[
                  const Divider(),
                  Text(
                    '${item.payerName.isEmpty ? 'M-Pesa payment' : item.payerName} · ${_money(item.amountCents)} · '
                    '${item.code}',
                    key: Key('wifi-till-check-${item.code}'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    'Came ${_time.format(item.receivedAt.toLocal())}'
                    '${item.usedOnSale == null ? ', not used on a sale yet' : ', used on sale ${item.usedOnSale}'}',
                  ),
                  for (final flag in item.flags) Text('• ${_flagInWords(item, flag)}'),
                  Text(
                    'Found in the till phone\'s messages, for ${_money(item.amountCents)}? Tap Checked. Not there? The '
                    'payment was made up${item.usedOnSale == null ? ': do not use it.' : ', and sale ${item.usedOnSale} was not paid.'}',
                    style: const TextStyle(fontStyle: FontStyle.italic),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: Key('wifi-till-checked-${item.code}'),
                      onPressed: () => _markChecked([item]),
                      child: const Text('Checked'),
                    ),
                  ),
                ],
                if (items.length > 1)
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton(
                      key: const Key('wifi-till-checked-all'),
                      onPressed: () => _markChecked(items),
                      child: Text('All ${items.length} checked'),
                    ),
                  ),
              ],
            ),
          ),
        ),
    ];
  }

  Future<void> _copy(String what, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    _say('$what copied.');
  }

  static String _answerInWords(String answer) => switch (answer) {
        'recorded' => 'Payment received',
        'already_have_it' => 'Payment already here (sent twice)',
        'not_a_payment' => 'Not a payment received - dropped unread',
        'from_a_person' => 'Refused: it came from a person\'s number, not from M-Pesa',
        'no_sender' => 'Refused: the phone did not say who sent the message',
        'too_many' => 'Refused: too many messages in an hour',
        'too_long' => 'Refused: too long to be an SMS',
        'bad_key' => 'Refused: wrong key - set the phone up again',
        'test' => 'Test from the phone: it works',
        _ => answer,
      };

  @override
  Widget build(BuildContext context) {
    final listener = ref.watch(wifiTillListenerProvider);
    if (!listener.supported) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final addresses = _addresses;
    final key = listener.key;
    final address = _address;
    final target = address == null ? null : '$address:$wifiTillPort';
    final other = listener.enabled ? null : ref.read(lanSyncServiceProvider).tillPeer;
    return Card(
      key: const Key('wifi-till-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Over the shop\'s Wi-Fi (works with no internet)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text(
              'This device can receive the till phone\'s M-Pesa messages itself, over your shop\'s own network. Every till of '
              'the shop can then check a payment even when the internet is down. The till phone keeps passing the messages '
              'on to the shop server too. The till phone and this device must be on the same Wi-Fi or router, and this '
              'device must be on, with NexaPOS open.',
            ),
            const SizedBox(height: 8),
            if (_checks != null) ..._checksSection(theme, _checks!),
            SwitchListTile(
              key: const Key('wifi-till-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Receive M-Pesa messages on this device'),
              value: listener.enabled,
              onChanged: _busy ? null : (on) => on ? _turnOn() : _turnOff(),
            ),
            if (other != null)
              Text(
                'Another device of the shop (${other.address}) receives them now. Only one device should: turn it off there '
                'first to receive them here.',
                key: const Key('wifi-till-other'),
                style: theme.textTheme.bodySmall,
              ),
            if (listener.enabled && listener.error != null)
              Text(listener.error!, key: const Key('wifi-till-error'), style: TextStyle(color: theme.colorScheme.error)),
            if (listener.listening) ...[
              Text(
                target == null
                    ? 'Receiving, but this device has no network address: connect it to the shop\'s Wi-Fi or router.'
                    : 'Receiving at http://$target/payment',
                key: const Key('wifi-till-address'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (addresses != null && addresses.length > 1) ...[
                const SizedBox(height: 4),
                Text('This device is on more than one network. Pick the one the till phone uses:', style: theme.textTheme.bodySmall),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final a in addresses)
                      ChoiceChip(
                        key: Key('wifi-till-address-${a.address}'),
                        label: Text('${a.address} (${a.adapter})'),
                        selected: a.address == address,
                        onSelected: (_) => setState(() => _address = a.address),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    key: const Key('wifi-till-setup'),
                    onPressed: target == null || key == null ? null : _setUpPhone,
                    child: Text(_showSetup ? 'Hide the setup code' : 'Set up the till phone'),
                  ),
                  TextButton(key: const Key('wifi-till-new-key'), onPressed: _newKey, child: const Text('New key')),
                ],
              ),
              if (_showSetup && target != null && key != null)
                _SetupPanel(address: target, wifiKey: key, onCopy: _copy),
              const SizedBox(height: 8),
              Text(
                'Tip: in your router\'s settings, reserve this device\'s address ($address) so it never changes. If it does '
                'change, the Android app finds this device again by itself; an iPhone\'s Shortcuts must be given the new '
                'address. To check from the till phone, open http://$target in its browser: it should say NexaPOS is '
                'receiving payments.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text('Messages from the till phone since NexaPOS was opened', style: theme.textTheme.labelLarge),
              if (listener.recentMessages.isEmpty)
                Text('None yet.', key: const Key('wifi-till-no-messages'), style: theme.textTheme.bodySmall)
              else
                for (final message in listener.recentMessages.take(5))
                  Text(
                    '${_time.format(message.at.toLocal())} - ${_answerInWords(message.answer)}'
                    '${message.code == null ? '' : ' (${message.code})'}',
                    style: theme.textTheme.bodySmall,
                  ),
            ],
            if (_waiting > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '$_waiting M-Pesa ${_waiting == 1 ? 'code was' : 'codes were'} used here while the shop server could not be '
                  'asked. NexaPOS tells the server by itself once this device is online.',
                  key: const Key('wifi-till-waiting'),
                ),
              ),
            for (final conflict in _conflicts)
              Container(
                key: Key('wifi-till-conflict-${conflict.code}'),
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: theme.colorScheme.errorContainer, borderRadius: BorderRadius.circular(12)),
                child: Text(
                  'Check this payment: M-Pesa code ${conflict.code}'
                  '${conflict.amountCents == null ? '' : ' (${Money(conflict.amountCents!).format()})'} was used on sale '
                  '${conflict.saleNumber} over the Wi-Fi while the internet was down, but the shop server says sale '
                  '${conflict.otherSaleNumber} had already used it. One customer\'s payment may have paid for two sales.',
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SetupPanel extends StatelessWidget {
  const _SetupPanel({required this.address, required this.wifiKey, required this.onCopy});

  final String address;
  final String wifiKey;
  final Future<void> Function(String what, String value) onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final link = wifiTillSetupLink(key: wifiKey, address: address);
    Widget copyRow(String what, String value, Key key) => Row(
          children: [
            Expanded(child: SelectableText(value, style: const TextStyle(fontFamily: 'monospace', fontSize: 13))),
            TextButton(key: key, onPressed: () => onCopy(what, value), child: const Text('Copy')),
          ],
        );
    return Container(
      key: const Key('wifi-till-setup-panel'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'On the till phone, open the camera and point it at this code. It opens a page with the steps.\n'
            'iPhone: two more Shortcuts automations, next to the ones that pass messages on to the shop server.\n'
            "Android: tap Copy link on that page, then in NexaPOS open Settings > M-Pesa Till Phone > M-Pesa messages "
            "from this phone, paste the link under Over the shop's Wi-Fi, and tap Turn on.",
          ),
          const SizedBox(height: 12),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: QrImageView(key: const Key('wifi-till-qr'), data: link, size: 220, backgroundColor: Colors.white),
            ),
          ),
          const SizedBox(height: 12),
          Text('Link (for the Android app)', style: theme.textTheme.labelLarge),
          copyRow('Link', link, const Key('wifi-till-copy-link')),
          Text('Address (for the iPhone Shortcuts)', style: theme.textTheme.labelLarge),
          copyRow('Address', 'http://$address/payment', const Key('wifi-till-copy-address')),
          Text('Key (for the iPhone Shortcuts only)', style: theme.textTheme.labelLarge),
          copyRow('Key', wifiKey, const Key('wifi-till-copy-key')),
          Text(
            'Give this key to the till phone only. Every message sent with it is checked against the shop server, and one '
            'that may be made up is listed under Payments to check; but while the internet is down a made-up message can '
            'still be used at checkout before it is found.',
            key: const Key('wifi-till-key-warning'),
            style: TextStyle(color: theme.colorScheme.error, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.title, required this.action});
  final String title;
  final String action;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_password.text.isEmpty) return;
    Navigator.pop(context, _password.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const Key('wifi-till-password'),
        controller: _password,
        obscureText: true,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          labelText: 'Your password',
          helperText: 'Your own NexaPOS password. Only an administrator can do this.',
          helperMaxLines: 2,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('wifi-till-password-ok'), onPressed: _submit, child: Text(widget.action)),
      ],
    );
  }
}

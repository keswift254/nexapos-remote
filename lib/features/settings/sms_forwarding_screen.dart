import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../data/payments/sms_forwarding.dart';

/// "M-Pesa messages from this phone": an Android phone that gets the till's payment messages passes them on to the
/// shop, like the iPhone Shortcut does. Opened from Settings > M-Pesa Till Phone ("Use this phone", key filled in), or
/// from the first screen of a phone that does nothing else ("This phone only passes on M-Pesa messages").
class SmsForwardingScreen extends ConsumerStatefulWidget {
  const SmsForwardingScreen({super.key, this.initialKey, this.address, this.httpClient, this.supported});

  /// A key (or set-up link) to fill in.
  final String? initialKey;

  /// Where messages go; the shop's own address unless given.
  final String? address;

  /// For tests.
  final http.Client? httpClient;
  final bool? supported;

  @override
  ConsumerState<SmsForwardingScreen> createState() => _SmsForwardingScreenState();
}

class _SmsForwardingScreenState extends ConsumerState<SmsForwardingScreen> with WidgetsBindingObserver {
  late final TextEditingController _key = TextEditingController(text: widget.initialKey ?? '');
  late final http.Client _client = widget.httpClient ?? http.Client();
  SmsForwardingStatus? _status;
  bool _busy = false;
  String? _problem;
  String? _note;
  bool _permissionHelp = false;

  /// What was being switched on when Android said no ('server' or 'wifi'): finished by itself when the person comes
  /// back from App info with the permission allowed (owner, 2026-12-30: Android 15's "App was denied access to SMS").
  String? _waitingForPermission;
  Timer? _timer;
  final TextEditingController _wifiLink = TextEditingController();
  bool _wifiBusy = false;
  bool _wifiTesting = false;
  String? _wifiProblem;
  String? _wifiNote;

  bool get _supported => widget.supported ?? smsForwardingSupported;
  String get _address => widget.address ?? paymentIngestAddress();
  SmsForwarding get _forwarding => ref.read(smsForwardingProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_supported) {
      unawaited(_refresh());
      _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _key.dispose();
    _wifiLink.dispose();
    if (widget.httpClient == null) _client.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final status = await _forwarding.status();
      if (mounted) setState(() => _status = status);
    } on Object {
      // The next refresh tries again.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _supported) unawaited(_backFromSettings());
  }

  /// Back in NexaPOS (from App info, most likely): if SMS is now allowed, finish what was being switched on.
  Future<void> _backFromSettings() async {
    await _refresh();
    final waiting = _waitingForPermission;
    if (waiting == null || _status?.permission != true || !mounted || _busy || _wifiBusy) return;
    _waitingForPermission = null;
    setState(() => _permissionHelp = false);
    if (waiting == 'wifi') {
      await _turnOnWifi();
    } else if (waiting == 'server') {
      await _turnOn();
    }
  }

  /// Android refused SMS. From Android 13 it refuses at once, without asking, for an app installed from a file (not
  /// from a store) - "Restricted setting", or on Android 15 and later "App was denied access to SMS". Only the person
  /// can lift that, in App info: say exactly how, right away, with the button.
  Future<void> _explainDenied(String waitingFor) async {
    _waitingForPermission = waitingFor;
    setState(() => _permissionHelp = true);
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('sms-denied-dialog'),
        icon: const Icon(Icons.sms_failed_outlined),
        title: const Text('Allow NexaPOS to receive SMS'),
        content: const SingleChildScrollView(child: Text(_permissionSteps)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Later')),
          FilledButton.icon(
            key: const Key('sms-denied-open-settings'),
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.settings_outlined),
            label: const Text('Open App info'),
          ),
        ],
      ),
    );
    if (open == true) await _forwarding.openAppSettings();
  }

  static const _permissionSteps =
      'Android blocks text messages for apps installed from a file (not from the Play Store) - that is the "App was '
      'denied access to SMS" or "Restricted setting" message. To allow it:\n'
      '1. Tap Open App info.\n'
      '2. Tap the three dots at the top right > Allow restricted settings, and confirm with your PIN or fingerprint.\n'
      '3. Tap Permissions > SMS > Allow.\n'
      '4. Come back to NexaPOS: it switches on by itself.\n\n'
      'No "Allow restricted settings" in the three dots? Tap Permissions > SMS once first (Android says it is '
      'restricted), go back, and look again.';

  static const _movedToWifi = 'That is the PC\'s Wi-Fi link. It goes in the box below, Over the shop\'s Wi-Fi, so it '
      'was moved there: tap Turn on under it.';

  Future<void> _turnOn() async {
    final key = tillPhoneKeyFrom(_key.text);
    setState(() {
      _problem = null;
      _note = null;
    });
    if (key == null) {
      // The PC shows two keys: the owner pasted the Wi-Fi one (nwk_) here, 2026-12-06.
      final wifiLink = wifiTillSetupFrom(_key.text);
      if (wifiLink != null || _key.text.contains('nwk_')) {
        setState(() {
          if (_status?.wifiEnabled == true) {
            _problem = 'That is the PC\'s Wi-Fi key, and sending over the shop\'s Wi-Fi is already on (below). This box '
                'takes the shop server key: it starts with npk_.';
          } else if (wifiLink != null) {
            _wifiLink.text = _key.text.trim();
            _key.clear();
            _problem = _movedToWifi;
          } else {
            _problem = 'That is the PC\'s Wi-Fi key. It goes in the box below, Over the shop\'s Wi-Fi: paste the Link '
                'from the PC there (not the Key).';
          }
        });
        return;
      }
      setState(() => _problem = 'Paste the till phone key (it starts with npk_) or the set-up link the PC shows.');
      return;
    }
    setState(() => _busy = true);
    try {
      final check = await checkTillPhoneKey(_client, address: _address, key: key);
      if (check == TillKeyCheck.refused) {
        setState(() => _problem = 'The shop does not know this key. On the PC, open Settings > M-Pesa Till Phone and set '
            'up a phone again, then paste the new key.');
        return;
      }
      if (check == TillKeyCheck.unknown) {
        _note = 'The key could not be checked just now (no internet?). Messages wait on this phone and go as soon as it '
            'is online.';
      }
      final allowed = await _forwarding.requestPermission();
      if (!allowed) {
        setState(() => _problem = 'Android has not let NexaPOS receive text messages yet, so nothing was switched on.');
        if (mounted) await _explainDenied('server');
        return;
      }
      final on = await _forwarding.enable(key: key, address: _address);
      if (!on) {
        setState(() => _problem = 'That is not a till phone key.');
        return;
      }
      _permissionHelp = false;
      await _refresh();
    } on Object catch (e) {
      setState(() => _problem = 'Could not switch it on: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _allowAgain() async {
    final allowed = await _forwarding.requestPermission();
    await _refresh();
    if (!allowed && mounted) {
      setState(() => _permissionHelp = true);
      await _explainDenied('again');
    }
  }

  Future<void> _turnOff() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop passing messages on?'),
        content: const Text('Payments to your till will no longer reach NexaPOS from this phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it on')),
          FilledButton(key: const Key('sms-turn-off-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Stop')),
        ],
      ),
    );
    if (sure != true) return;
    await _forwarding.disable();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('M-Pesa messages from this phone')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!_supported)
            const Card(
              key: Key('sms-not-android'),
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Passing messages on from the phone itself works on Android phones. On an iPhone, use the Shortcut: on '
                  'the PC, open Settings > M-Pesa Till Phone and set up a phone - the page it shows explains the steps.',
                ),
              ),
            )
          else ...[
            // What to do first, then what went wrong right under it (on a phone the bottom of the page is out of
            // sight), and how it works last.
            _statusCard(theme),
            if (_permissionHelp ||
                ((_status?.enabled == true || _status?.wifiEnabled == true) && _status?.permission == false))
              _permissionHelpCard(theme),
            const SizedBox(height: 8),
            _wifiCard(theme),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('How it works', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 8),
                    const Text(
                      'This phone gets the M-Pesa (or bank) message when a customer pays your till or paybill. Switched '
                      'on, NexaPOS passes each payment message on to your shop, so your tills can check a customer\'s code '
                      'against the real message.\n\nOnly messages from MPESA and banks that mention Ksh, KES or Confirmed '
                      'leave the phone - never a message from a person\'s number. It works with NexaPOS closed; without '
                      'internet the messages wait and go later.',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusCard(ThemeData theme) {
    final status = _status;
    if (status == null) {
      return const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('Checking...')));
    }
    if (status.enabled) {
      final working = status.working;
      return Card(
        key: const Key('sms-status-on'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(working ? Icons.check_circle : Icons.warning_amber_rounded,
                      color: working ? Colors.green.shade700 : theme.colorScheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      working ? 'On: payment messages are passed on' : 'On, but Android does not let it receive messages',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              if (status.keyEnd != null) Text('Key ending ...${status.keyEnd}', style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              Text('Last message', style: theme.textTheme.labelLarge),
              if (status.lastAt != null)
                Text('${DateFormat('d MMM, HH:mm').format(status.lastAt!)} from ${status.lastSender ?? 'unknown'}'),
              Text(smsForwardingResultWords(status.lastResult), key: const Key('sms-last-result')),
              if (status.waiting > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    status.waiting == 1 ? '1 message is waiting for internet.' : '${status.waiting} messages are waiting for internet.',
                    key: const Key('sms-waiting'),
                  ),
                ),
              Text('Payments passed on from this phone: ${status.passedOn}', style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!working)
                    FilledButton(key: const Key('sms-allow-again'), onPressed: _allowAgain, child: const Text('Allow messages again')),
                  OutlinedButton(key: const Key('sms-turn-off'), onPressed: _turnOff, child: const Text('Turn off')),
                ],
              ),
              ..._messages(theme),
            ],
          ),
        ),
      );
    }
    return Card(
      key: const Key('sms-status-off'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Off', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              key: const Key('sms-key-field'),
              controller: _key,
              decoration: const InputDecoration(
                labelText: 'Till phone key or set-up link',
                hintText: 'npk_...',
                border: OutlineInputBorder(),
              ),
              minLines: 1,
              maxLines: 3,
            ),
            const SizedBox(height: 4),
            Text(
              'On the PC: Settings > M-Pesa Till Phone > Set up a phone shows the key once, with a Copy button. Send it '
              'to this phone (WhatsApp to yourself, for example) and paste it here.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('sms-turn-on'),
              onPressed: _busy ? null : _turnOn,
              child: Text(_busy ? 'Switching on...' : 'Turn on'),
            ),
            ..._messages(theme),
          ],
        ),
      ),
    );
  }

  // ---- over the shop's Wi-Fi, to the PC -----------------------------------------------------------------------------

  Future<void> _turnOnWifi() async {
    setState(() {
      _wifiProblem = null;
      _wifiNote = null;
    });
    if (wifiTillSetupFrom(_wifiLink.text) == null) {
      final text = _wifiLink.text;
      setState(() {
        if (text.contains('npk_')) {
          _wifiProblem = _status?.enabled == true
              ? 'That is the shop server key, and passing on to the shop server is already on (above). This box takes '
                  'the Link from the PC.'
              : 'That is the shop server key: it goes in the box above.';
        } else if (text.contains('nwk_') && !text.contains('a=')) {
          _wifiProblem = 'That is only the key. On the PC, copy the Link (the first row, for the Android app): it also '
              'carries the PC\'s address.';
        } else {
          _wifiProblem = 'Paste the link the PC shows (Settings > M-Pesa Till Phone > Over the shop\'s Wi-Fi > '
              'Set up the till phone). It starts with https://nexapos.cc/lite/phone.html#w=';
        }
      });
      return;
    }
    setState(() => _wifiBusy = true);
    try {
      final allowed = await _forwarding.requestPermission();
      if (!allowed) {
        setState(() => _wifiProblem = 'Android has not let NexaPOS receive text messages yet, so nothing was switched on.');
        if (mounted) await _explainDenied('wifi');
        return;
      }
      if (!await _forwarding.enableWifi(_wifiLink.text.trim())) {
        setState(() => _wifiProblem = 'That is not the link the PC shows.');
        return;
      }
      _wifiLink.clear();
      _permissionHelp = false;
      if (_problem == _movedToWifi) _problem = null;
      await _refresh();
      await _testWifi();
    } on Object catch (e) {
      setState(() => _wifiProblem = 'Could not switch it on: $e');
    } finally {
      if (mounted) setState(() => _wifiBusy = false);
    }
  }

  Future<void> _testWifi() async {
    setState(() {
      _wifiTesting = true;
      _wifiProblem = null;
      _wifiNote = null;
    });
    try {
      final answer = await _forwarding.testWifi();
      if (!mounted) return;
      final status = answer.status;
      setState(() {
        if (status != null && status >= 200 && status < 300) {
          _wifiNote = 'The PC answered: it takes this phone\'s messages (${answer.address}).';
        } else if (status == 401 || status == 403) {
          _wifiProblem = 'The PC refused this phone\'s key. On the PC, show the setup code again (or make a new key), '
              'turn this off and paste the new link.';
        } else if (status == null) {
          _wifiProblem = 'The PC could not be reached. Check that this phone is on the shop\'s Wi-Fi, that the PC is on '
              'with NexaPOS open, and that the PC shows "Receiving at ...". Messages wait here and are tried again.';
        } else {
          _wifiProblem = 'The PC answered $status. Set this phone up again from the PC.';
        }
      });
      await _refresh();
    } on Object catch (e) {
      if (mounted) setState(() => _wifiProblem = 'The PC could not be asked: $e');
    } finally {
      if (mounted) setState(() => _wifiTesting = false);
    }
  }

  Future<void> _turnOffWifi() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop sending to the PC?'),
        content: const Text('Payments will no longer reach the shop\'s PC over the Wi-Fi from this phone. Passing them on to '
            'the shop server is not changed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it on')),
          FilledButton(key: const Key('sms-wifi-off-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Stop')),
        ],
      ),
    );
    if (sure != true) return;
    await _forwarding.disableWifi();
    setState(() {
      _wifiProblem = null;
      _wifiNote = null;
    });
    await _refresh();
  }

  Widget _wifiCard(ThemeData theme) {
    final status = _status;
    if (status == null) return const SizedBox.shrink();
    final messages = [
      if (_wifiProblem != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_wifiProblem!, key: const Key('sms-wifi-problem'), style: TextStyle(color: theme.colorScheme.error)),
        ),
      if (_wifiNote != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_wifiNote!, key: const Key('sms-wifi-note'), style: TextStyle(color: Colors.green.shade800)),
        ),
    ];
    return Card(
      key: Key(status.wifiEnabled ? 'sms-wifi-on' : 'sms-wifi-off'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Over the shop\'s Wi-Fi, to the PC', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Also sends each payment message straight to the shop\'s PC on your own network, so the tills can check '
              'payments when the internet is down. This phone must be on the shop\'s Wi-Fi.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (status.wifiEnabled) ...[
              Text('On: sending to the PC at ${status.wifiAddress ?? '?'}', key: const Key('sms-wifi-address')),
              if (status.wifiLastAt != null)
                Text('Last message: ${DateFormat('d MMM, HH:mm').format(status.wifiLastAt!)}', style: theme.textTheme.bodySmall),
              Text(smsForwardingWifiResultWords(status.wifiLastResult), key: const Key('sms-wifi-last-result')),
              if (status.wifiWaiting > 0)
                Text(
                  status.wifiWaiting == 1
                      ? '1 message is waiting for the PC.'
                      : '${status.wifiWaiting} messages are waiting for the PC.',
                  key: const Key('sms-wifi-waiting'),
                ),
              Text('Payments sent to the PC: ${status.wifiPassedOn}', style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    key: const Key('sms-wifi-test'),
                    onPressed: _wifiTesting ? null : _testWifi,
                    child: Text(_wifiTesting ? 'Checking...' : 'Test'),
                  ),
                  OutlinedButton(key: const Key('sms-wifi-turn-off'), onPressed: _turnOffWifi, child: const Text('Turn off')),
                ],
              ),
            ] else ...[
              TextField(
                key: const Key('sms-wifi-link'),
                controller: _wifiLink,
                decoration: const InputDecoration(
                  labelText: 'Set-up link from the PC',
                  hintText: 'https://nexapos.cc/lite/phone.html#w=...',
                  border: OutlineInputBorder(),
                ),
                minLines: 1,
                maxLines: 3,
              ),
              const SizedBox(height: 4),
              Text(
                'On the PC: Settings > M-Pesa Till Phone > Over the shop\'s Wi-Fi > Set up the till phone. Scan its code with '
                'this phone\'s camera and tap Copy link on the page that opens, or copy the link on the PC and send it to this '
                'phone. Then paste it here.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              FilledButton(
                key: const Key('sms-wifi-turn-on'),
                onPressed: _wifiBusy ? null : _turnOnWifi,
                child: Text(_wifiBusy ? 'Switching on...' : 'Turn on'),
              ),
            ],
            ...messages,
          ],
        ),
      ),
    );
  }

  /// What went wrong (or what to know) after "Turn on", shown right under the button.
  List<Widget> _messages(ThemeData theme) => [
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_problem!, key: const Key('sms-problem'), style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_note!, key: const Key('sms-note'), style: theme.textTheme.bodySmall),
          ),
      ];

  Widget _permissionHelpCard(ThemeData theme) {
    return Card(
      key: const Key('sms-permission-help'),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Let NexaPOS receive text messages', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            const Text(_permissionSteps),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const Key('sms-open-settings'),
              onPressed: () => _forwarding.openAppSettings(),
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Open App info'),
            ),
          ],
        ),
      ),
    );
  }
}

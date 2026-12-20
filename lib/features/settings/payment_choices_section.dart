import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:intl/intl.dart';
import '../../data/payments/payment_options_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../../domain/services/paystack_credentials_service.dart';
import '../../domain/services/sensitive_action_service.dart';
import 'sensitive_action_dialog.dart';

/// Safaricom's green, as on the cart's M-Pesa choice.
const _mpesaGreen = Color(0xFF00A651);

/// Asks for the administrator's approval (password and authenticator), then saves the shop's payment choices. Returns
/// the saved choices, or null when nothing was saved (the reason is shown). [save] does the call itself.
Future<PaymentOptions?> savePaymentChoices(
  BuildContext context,
  WidgetRef ref,
  Future<PaymentOptions> Function(PaymentOptionsGateway gateway, String baseUrl, String apiKey) save,
) async {
  final approval = await requestSensitiveApproval(context, action: 'Change payment settings');
  if (approval == null || !context.mounted) return null;
  await ref.read(sensitiveActionProvider).consume(approval, 'Change payment settings');
  try {
    final credentials = await ref.read(paystackCredentialsServiceProvider).load();
    final saved = await save(ref.read(paymentOptionsGatewayProvider), credentials.baseUrl, credentials.apiKey);
    ref.invalidate(paymentOptionsProvider);
    return saved;
  } on PaystackException catch (e) {
    if (context.mounted) _say(context, e.message);
  } on PaystackOfflineException catch (e) {
    if (context.mounted) {
      _say(context, e.timedOut ? 'The shop\'s server is taking a while to answer. Try again in a moment.' : 'Could not reach the shop\'s server. Check the internet and try again.');
    }
  }
  return null;
}

void _say(BuildContext context, String message) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

/// The top of Settings > Payment Settings: Paystack and M-Pesa Daraja (the shop's own keys) switched on or off, and which
/// one sends the M-Pesa prompts when both are on. [canChange]: this is the shop's main device in the installed app (the
/// shop's server refuses any other); every other device sees the same choices, read only.
class PaymentChoicesSection extends ConsumerStatefulWidget {
  const PaymentChoicesSection({super.key, required this.canChange, this.paystackPayouts});

  final bool canChange;
  /// The payout details belonging to Paystack, shown directly below its switch.
  final Widget? paystackPayouts;

  @override
  ConsumerState<PaymentChoicesSection> createState() => _PaymentChoicesSectionState();
}

class _PaymentChoicesSectionState extends ConsumerState<PaymentChoicesSection> {
  bool _saving = false;

  Future<void> _change({bool? paystack, bool? daraja, String? via, bool forget = false, String? done}) async {
    setState(() => _saving = true);
    final saved = await savePaymentChoices(
      context,
      ref,
      (gateway, baseUrl, apiKey) => gateway.save(
        baseUrl: baseUrl,
        apiKey: apiKey,
        paystackEnabled: paystack,
        darajaEnabled: daraja,
        promptVia: via,
        forgetDaraja: forget,
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (saved != null) _say(context, done ?? 'Payment settings saved.');
  }

  Future<void> _openKeys(PaymentOptions options) async {
    final saved = await Navigator.of(context).push<PaymentOptions>(
      MaterialPageRoute(builder: (_) => DarajaKeysScreen(current: options)),
    );
    if (saved != null && mounted) {
      _say(context, saved.promptVia == 'daraja'
          ? 'Safaricom accepted the keys. M-Pesa prompts now go to your own ${saved.daraja.isPaybill ? 'paybill' : 'till'}.'
          : 'Safaricom accepted the keys. They are saved.');
    }
  }

  Future<void> _turnDaraja(PaymentOptions options, bool on) async {
    if (on && !options.daraja.configured) {
      await _openKeys(options);
      return;
    }
    await _change(daraja: on, via: on ? 'daraja' : null);
  }

  Future<void> _forget() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove the Daraja keys?'),
        content: const Text(
          'M-Pesa Daraja is turned off and the keys are deleted from the shop\'s server. To use it again, enter the keys again.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (sure == true && mounted) await _change(forget: true, done: 'The Daraja keys were removed.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final optionsAsync = ref.watch(paymentOptionsProvider);
    return Card(
      key: const Key('payment-choices'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: optionsAsync.when(
          loading: () => const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
          error: (error, _) => ListTile(
            leading: const Icon(Icons.cloud_off_outlined),
            title: const Text('Could not load the payment choices'),
            subtitle: Text(error is PaystackException
                ? error.message
                : error is PaystackOfflineException
                    ? 'Could not reach the shop\'s server. Check the internet.'
                    : '$error'),
            trailing: TextButton(onPressed: () => ref.invalidate(paymentOptionsProvider), child: const Text('Try again')),
          ),
          data: (options) {
            if (options == null) return const SizedBox.shrink();
            final busy = _saving || !widget.canChange;
            final details = options.daraja;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text('How customers pay by M-Pesa prompt and card', style: theme.textTheme.titleMedium),
                ),
                if (!widget.canChange)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Text(
                      'Only the shop\'s main device, in the installed app, can change these.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                SwitchListTile(
                  key: const Key('paystack-switch'),
                  value: options.paystackEnabled,
                  onChanged: busy ? null : (on) => _change(paystack: on),
                  title: const Text('Paystack'),
                  subtitle: const Text('M-Pesa prompts and card payments through Paystack, paid out to your bank or M-Pesa '
                      'the next business day.'),
                ),
                if (widget.paystackPayouts != null)
                  Padding(
                    key: const Key('paystack-payouts'),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Paystack payouts', style: theme.textTheme.titleMedium),
                        const SizedBox(height: 8),
                        widget.paystackPayouts!,
                      ],
                    ),
                  ),
                SwitchListTile(
                  key: const Key('daraja-switch'),
                  value: options.darajaEnabled,
                  onChanged: busy ? null : (on) => _turnDaraja(options, on),
                  activeThumbColor: _mpesaGreen,
                  title: const Text('M-Pesa Daraja (your own keys)'),
                  subtitle: const Text('M-Pesa prompts paid straight into your own till or paybill, with the keys from '
                      'Safaricom\'s Daraja portal.'),
                ),
                if (options.paystackEnabled && options.darajaEnabled && details.configured)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Use for M-Pesa prompts', style: theme.textTheme.labelLarge),
                        const SizedBox(height: 6),
                        SegmentedButton<String>(
                          key: const Key('prompt-via'),
                          segments: const [
                            ButtonSegment(value: 'paystack', label: Text('Paystack')),
                            ButtonSegment(value: 'daraja', label: Text('M-Pesa Daraja')),
                          ],
                          selected: {options.promptVia ?? 'paystack'},
                          onSelectionChanged: busy
                              ? null
                              : (chosen) => _change(
                                    paystack: true,
                                    daraja: true,
                                    via: chosen.single,
                                    done: chosen.single == 'daraja'
                                        ? 'M-Pesa prompts now go to your own ${details.isPaybill ? 'paybill' : 'till'}.'
                                        : 'M-Pesa prompts now go through Paystack.',
                                  ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'The cart shows one M-Pesa button, which uses this. Card payments are always through Paystack.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                if (!options.paystackEnabled && !options.darajaEnabled)
                  Padding(
                    key: const Key('prompts-off'),
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text(
                      'M-Pesa prompts are off. Customers can still pay cash, or pay your till or paybill themselves '
                      '(Pochi/Buy Goods/Paybill).',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                    ),
                  ),
                const Divider(height: 16),
                ListTile(
                  key: const Key('daraja-details'),
                  leading: Icon(Icons.key_outlined, color: details.configured ? _mpesaGreen : theme.colorScheme.outline),
                  title: Text(details.configured ? _describe(details) : 'No Daraja keys saved'),
                  subtitle: Text(details.configured
                      ? 'Key ending ${details.keyHint ?? '?'}${details.checkedAt == null ? '' : ' - checked with Safaricom ${DateFormat('d MMM yyyy').format(details.checkedAt!.toLocal())}'}'
                      : 'Enter them to take M-Pesa prompts into your own till or paybill.'),
                ),
                if (widget.canChange)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('daraja-edit'),
                          onPressed: _saving ? null : () => _openKeys(options),
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(details.configured ? 'Change Daraja details' : 'Enter Daraja keys'),
                        ),
                        if (details.configured)
                          TextButton(
                            key: const Key('daraja-remove'),
                            onPressed: _saving ? null : _forget,
                            child: const Text('Remove the keys'),
                          ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  static String _describe(DarajaDetails details) {
    final where = details.isPaybill
        ? 'Paybill ${details.shortcode}${details.account == null ? '' : ', account ${details.account}'}'
        : 'Till ${details.party} (store ${details.shortcode})';
    return details.environment == 'sandbox' ? '$where - sandbox (test)' : where;
  }
}

/// The M-Pesa Daraja details: till or paybill, its numbers, and the keys from Safaricom's Daraja portal. Saving sends them
/// once to the shop's server, which asks Safaricom whether they work before keeping them (encrypted); they are never shown
/// again. Pops with the saved choices.
class DarajaKeysScreen extends ConsumerStatefulWidget {
  const DarajaKeysScreen({super.key, required this.current});

  final PaymentOptions current;

  @override
  ConsumerState<DarajaKeysScreen> createState() => _DarajaKeysScreenState();
}

class _DarajaKeysScreenState extends ConsumerState<DarajaKeysScreen> {
  final _form = GlobalKey<FormState>();
  late String _environment = widget.current.daraja.environment ?? 'live';
  late String _type = widget.current.daraja.type ?? 'till';
  late final _shortcode = TextEditingController(text: widget.current.daraja.shortcode ?? '');
  late final _party = TextEditingController(text: widget.current.daraja.party ?? '');
  late final _account = TextEditingController(text: widget.current.daraja.account ?? '');
  final _consumerKey = TextEditingController();
  final _consumerSecret = TextEditingController();
  final _passkey = TextEditingController();
  bool _saving = false;

  bool get _hasKeys => widget.current.daraja.configured;

  @override
  void dispose() {
    for (final controller in [_shortcode, _party, _account, _consumerKey, _consumerSecret, _passkey]) {
      controller.dispose();
    }
    super.dispose();
  }

  String? _digits(String? value, String what) {
    final digits = (value ?? '').replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{5,8}$').hasMatch(digits)) return 'Enter the $what (5 to 8 digits).';
    return null;
  }

  String? _key(String? value, String what) {
    if ((value ?? '').trim().isEmpty) return _hasKeys ? null : 'Enter the $what.';
    return null;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final entry = DarajaEntry(
      environment: _environment,
      type: _type,
      shortcode: _shortcode.text.replaceAll(RegExp(r'\s'), ''),
      party: _party.text.replaceAll(RegExp(r'\s'), ''),
      account: _account.text,
      consumerKey: _consumerKey.text,
      consumerSecret: _consumerSecret.text,
      passkey: _passkey.text,
    );
    final current = widget.current;
    final saved = await savePaymentChoices(
      context,
      ref,
      (gateway, baseUrl, apiKey) => gateway.save(
        baseUrl: baseUrl,
        apiKey: apiKey,
        daraja: entry,
        // Entering the keys turns M-Pesa Daraja on and has it send the prompts (it can be switched back on the screen
        // before); changing them keeps what the shop chose.
        darajaEnabled: current.daraja.configured ? current.darajaEnabled : true,
        promptVia: current.daraja.configured ? null : 'daraja',
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (saved != null) Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final keep = _hasKeys ? 'Leave empty to keep the saved one' : null;
    final noSpaces = [FilteringTextInputFormatter.deny(RegExp(r'\s'))];
    return Scaffold(
      appBar: AppBar(title: const Text('M-Pesa Daraja')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Use the details of your app on Safaricom\'s Daraja portal (developer.safaricom.co.ke, My Apps) once Safaricom '
              'has taken it live for your till or paybill. They are sent once to the NexaPOS shop server, checked with '
              'Safaricom, kept encrypted, and never shown again.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            SegmentedButton<String>(
              key: const Key('daraja-type'),
              segments: const [
                ButtonSegment(value: 'till', label: Text('Till (Buy Goods)')),
                ButtonSegment(value: 'paybill', label: Text('Paybill')),
              ],
              selected: {_type},
              onSelectionChanged: _saving ? null : (chosen) => setState(() => _type = chosen.single),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const Key('daraja-shortcode'),
              controller: _shortcode,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: _type == 'till' ? 'Store number (head office number)' : 'Paybill number',
                helperText: _type == 'till' ? 'The number Safaricom gave with the till for Daraja, not the till number.' : null,
              ),
              validator: (value) => _digits(value, _type == 'till' ? 'store number' : 'paybill number'),
            ),
            // Room between fields: a hint under one box must not read as the title of the next (2.1.16 did).
            const SizedBox(height: 16),
            if (_type == 'till')
              TextFormField(
                key: const Key('daraja-party'),
                controller: _party,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Till number customers pay'),
                validator: (value) => _digits(value, 'till number'),
              )
            else
              TextFormField(
                key: const Key('daraja-account'),
                controller: _account,
                decoration: const InputDecoration(
                  labelText: 'Account number (optional)',
                  helperText: 'Empty: each sale\'s own number is the account.',
                ),
                validator: (value) => (value ?? '').trim().isEmpty || RegExp(r'^[A-Za-z0-9 \-]{1,12}$').hasMatch(value!.trim())
                    ? null
                    : 'Up to 12 letters, numbers, spaces and dashes.',
              ),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('daraja-consumer-key'),
              controller: _consumerKey,
              inputFormatters: noSpaces,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Consumer Key',
                helperText: _hasKeys ? 'Saved one ends ${widget.current.daraja.keyHint ?? '?'}. $keep.' : null,
              ),
              validator: (value) => _key(value, 'Consumer Key'),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('daraja-consumer-secret'),
              controller: _consumerSecret,
              obscureText: true,
              inputFormatters: noSpaces,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: 'Consumer Secret', helperText: keep),
              validator: (value) => _key(value, 'Consumer Secret'),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('daraja-passkey'),
              controller: _passkey,
              obscureText: true,
              inputFormatters: noSpaces,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: 'Passkey (Lipa na M-Pesa Online)', helperText: keep),
              validator: (value) => _key(value, 'Passkey'),
            ),
            const SizedBox(height: 16),
            Text('Keys for', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              key: const Key('daraja-environment'),
              segments: const [
                ButtonSegment(value: 'live', label: Text('Live (real money)')),
                ButtonSegment(value: 'sandbox', label: Text('Sandbox (test)')),
              ],
              selected: {_environment},
              onSelectionChanged: _saving ? null : (chosen) => setState(() => _environment = chosen.single),
            ),
            const SizedBox(height: 24),
            FilledButton(
              key: const Key('daraja-save'),
              onPressed: _saving ? null : _save,
              style: FilledButton.styleFrom(backgroundColor: _mpesaGreen, foregroundColor: Colors.white),
              child: _saving
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Check with Safaricom and save'),
            ),
          ],
        ),
      ),
    );
  }
}

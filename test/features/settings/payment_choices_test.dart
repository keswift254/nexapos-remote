import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexapos_mobile/data/payments/payment_options_gateway.dart';
import 'package:nexapos_mobile/data/payments/platform_http_client.dart';
import 'package:nexapos_mobile/data/payments/platform_onboarding_gateway.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/features/licensing/free_trial.dart';
import 'package:nexapos_mobile/features/settings/payment_choices_section.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart';

// Settings > Payment Settings (2.1.16): Paystack and M-Pesa Daraja (the shop's own keys) on or off, one of them chosen
// for the prompts when both are on. The shop's server keeps the choice and the keys (tests/integration/daraja.php in
// publish-platform); here, what the app sends and shows.

const _tillDetails = {
  'configured': true,
  'environment': 'live',
  'type': 'till',
  'shortcode': '174379',
  'party': '600000',
  'account': null,
  'key_hint': 'AbCd',
  'checked_at': '2026-12-20T10:00:00Z',
};

Map<String, dynamic> _answer({bool paystack = true, bool daraja = false, String? via = 'paystack', Map<String, dynamic>? details}) => {
  'success': true,
  'paystack_enabled': paystack,
  'daraja_enabled': daraja,
  'prompt_via': via,
  'daraja': details ?? {'configured': false},
};

Widget _host(Widget child, PaymentOptions? options) => ProviderScope(
  overrides: [paymentOptionsProvider.overrideWith((ref) async => options)],
  child: MaterialApp(home: Scaffold(body: ListView(children: [child]))),
);

void main() {
  group('what the app sends and reads', () {
    test('the shop\'s choices are read as its server gives them; never more than the key\'s last characters', () async {
      final gateway = PaymentOptionsGateway(MockClient((request) async {
        expect(request.url.queryParameters['action'], 'payment_options');
        expect(request.headers['Authorization'], 'Bearer device-key');
        return http.Response(jsonEncode(_answer(daraja: true, via: 'daraja', details: _tillDetails)), 200);
      }));
      final options = await gateway.load(baseUrl: 'http://localhost/index.php', apiKey: 'device-key');
      expect(options.paystackEnabled, isTrue);
      expect(options.darajaEnabled, isTrue);
      expect(options.promptVia, 'daraja');
      expect(options.daraja.configured, isTrue);
      expect(options.daraja.party, '600000');
      expect(options.daraja.keyHint, 'AbCd');
      expect(options.daraja.checkedAt, DateTime.utc(2026, 12, 20, 10));
      expect(PaymentOptions.fromJson(_answer(paystack: false, via: null)).promptVia, isNull, reason: 'both off: no way to prompt');
    });

    test('saving sends only what changed; empty keys keep the saved ones; a till sends no account', () async {
      final sent = <Map<String, dynamic>>[];
      final gateway = PaymentOptionsGateway(MockClient((request) async {
        expect(request.url.queryParameters['action'], 'payment_options_save');
        sent.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(jsonEncode(_answer()), 200);
      }));
      await gateway.save(baseUrl: 'http://localhost/index.php', apiKey: 'k', paystackEnabled: false);
      await gateway.save(
        baseUrl: 'http://localhost/index.php',
        apiKey: 'k',
        darajaEnabled: true,
        promptVia: 'daraja',
        daraja: const DarajaEntry(environment: 'live', type: 'till', shortcode: '174379', party: '600000', account: 'ignored',
            consumerKey: ' key ', consumerSecret: '', passkey: ''),
      );
      await gateway.save(baseUrl: 'http://localhost/index.php', apiKey: 'k', forgetDaraja: true);
      expect(sent[0], {'paystack_enabled': false});
      expect(sent[1], {
        'daraja_enabled': true,
        'prompt_via': 'daraja',
        'daraja': {
          'environment': 'live',
          'type': 'till',
          'shortcode': '174379',
          'party': '600000',
          'account': '',
          'consumer_key': 'key',
          'consumer_secret': '',
          'passkey': '',
        },
      });
      expect(sent[2], {'daraja_forget': true});
    });

    test('the server\'s refusal is shown in its own words; an older server says so plainly', () async {
      final refusing = PaymentOptionsGateway(MockClient((request) async => http.Response(
          jsonEncode({'success': false, 'message': 'Safaricom did not accept this Consumer Key and Consumer Secret.'}), 422)));
      await expectLater(
        refusing.save(baseUrl: 'http://localhost/index.php', apiKey: 'k', darajaEnabled: true),
        throwsA(isA<PaystackException>().having((e) => e.message, 'message', contains('Safaricom did not accept'))),
      );
      final older = PaymentOptionsGateway(MockClient((request) async =>
          http.Response(jsonEncode({'success': false, 'message': 'Unknown action.'}), 404)));
      await expectLater(
        older.load(baseUrl: 'http://localhost/index.php', apiKey: 'k'),
        throwsA(isA<PaystackException>().having((e) => e.message, 'message', contains('does not offer these payment choices yet'))),
      );
    });
  });

  group('the choices on the screen', () {
    testWidgets('Paystack payout details sit under Paystack and above Daraja', (tester) async {
      await tester.pumpWidget(_host(
        const PaymentChoicesSection(
          canChange: true,
          paystackPayouts: Text('Payments are set up.'),
        ),
        PaymentOptions.fromJson(_answer()),
      ));
      await tester.pumpAndSettle();
      final paystack = tester.getTopLeft(find.byKey(const Key('paystack-switch'))).dy;
      final payouts = tester.getTopLeft(find.byKey(const Key('paystack-payouts'))).dy;
      final daraja = tester.getTopLeft(find.byKey(const Key('daraja-switch'))).dy;
      expect(paystack, lessThan(payouts));
      expect(payouts, lessThan(daraja));
      expect(find.text('Payments are set up.'), findsOneWidget);
    });

    testWidgets('Paystack only (every shop until it chooses): no prompt choice, no Daraja keys', (tester) async {
      await tester.pumpWidget(_host(const PaymentChoicesSection(canChange: true), PaymentOptions.fromJson(_answer())));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('paystack-switch'))).value, isTrue);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('daraja-switch'))).value, isFalse);
      expect(find.byKey(const Key('prompt-via')), findsNothing);
      expect(find.text('No Daraja keys saved'), findsOneWidget);
      expect(find.text('Enter Daraja keys'), findsOneWidget);
      expect(find.byKey(const Key('daraja-remove')), findsNothing);
    });

    testWidgets('both on: the shop picks which one sends the M-Pesa prompts', (tester) async {
      await tester.pumpWidget(_host(const PaymentChoicesSection(canChange: true),
          PaymentOptions.fromJson(_answer(daraja: true, via: 'daraja', details: _tillDetails))));
      await tester.pumpAndSettle();
      final choice = tester.widget<SegmentedButton<String>>(find.byKey(const Key('prompt-via')));
      expect(choice.selected, {'daraja'});
      expect(find.text('Till 600000 (store 174379)'), findsOneWidget);
      expect(find.textContaining('Key ending AbCd'), findsOneWidget);
      expect(find.text('Change Daraja details'), findsOneWidget);
      expect(find.byKey(const Key('daraja-remove')), findsOneWidget);
    });

    testWidgets('both off: the screen says customers can only pay cash or the till themselves', (tester) async {
      await tester.pumpWidget(_host(const PaymentChoicesSection(canChange: true),
          PaymentOptions.fromJson(_answer(paystack: false, via: null, details: _tillDetails))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('prompts-off')), findsOneWidget);
      expect(find.byKey(const Key('prompt-via')), findsNothing);
    });

    testWidgets('another device sees the same choices but cannot change them', (tester) async {
      await tester.pumpWidget(_host(const PaymentChoicesSection(canChange: false),
          PaymentOptions.fromJson(_answer(daraja: true, via: 'paystack', details: _tillDetails))));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('paystack-switch'))).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('daraja-switch'))).onChanged, isNull);
      expect(tester.widget<SegmentedButton<String>>(find.byKey(const Key('prompt-via'))).onSelectionChanged, isNull);
      expect(find.byKey(const Key('daraja-edit')), findsNothing);
      expect(find.textContaining('Only the shop\'s main device'), findsOneWidget);
    });

    testWidgets('a paybill and sandbox keys are named as such', (tester) async {
      await tester.pumpWidget(_host(const PaymentChoicesSection(canChange: true), PaymentOptions.fromJson(_answer(daraja: true, via: 'daraja',
          details: {..._tillDetails, 'type': 'paybill', 'shortcode': '600100', 'party': null, 'account': 'SHOP 1', 'environment': 'sandbox'}))));
      await tester.pumpAndSettle();
      expect(find.text('Paybill 600100, account SHOP 1 - sandbox (test)'), findsOneWidget);
    });
  });

  group('the Daraja form', () {
    Future<void> open(WidgetTester tester, PaymentOptions current) async {
      // Tall enough for the whole form at once.
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(child: MaterialApp(home: DarajaKeysScreen(current: current))));
      await tester.pumpAndSettle();
    }

    Future<void> save(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('daraja-save')));
      await tester.tap(find.byKey(const Key('daraja-save')));
      await tester.pumpAndSettle();
    }

    testWidgets('first time: the numbers and all three keys are needed before anything is sent', (tester) async {
      await open(tester, PaymentOptions.fromJson(_answer()));
      await save(tester);
      expect(find.text('Enter the store number (5 to 8 digits).'), findsOneWidget);
      expect(find.text('Enter the till number (5 to 8 digits).'), findsOneWidget);
      expect(find.text('Enter the Consumer Key.'), findsOneWidget);
      expect(find.text('Enter the Consumer Secret.'), findsOneWidget);
      expect(find.text('Enter the Passkey.'), findsOneWidget);
      // Nothing was sent: no approval was asked for.
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets("the store number's hint sits clear of the till box, so it does not read as the till box's title", (tester) async {
      await open(tester, PaymentOptions.fromJson(_answer()));
      final hint = tester.getRect(find.text('The number Safaricom gave with the till for Daraja, not the till number.'));
      final tillBox = tester.getRect(find.byKey(const Key('daraja-party')));
      expect(tillBox.top - hint.bottom, greaterThanOrEqualTo(12), reason: '2.1.16 had them touching');
      final keyHint = find.byKey(const Key('daraja-consumer-key'));
      final secretBox = tester.getRect(find.byKey(const Key('daraja-consumer-secret')));
      expect(secretBox.top - tester.getRect(keyHint).bottom, greaterThanOrEqualTo(12));
    });

    testWidgets('a paybill needs no till number; its account is optional but checked', (tester) async {
      await open(tester, PaymentOptions.fromJson(_answer()));
      await tester.tap(find.text('Paybill'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('daraja-party')), findsNothing);
      await tester.enterText(find.byKey(const Key('daraja-account')), 'way too long account');
      await save(tester);
      expect(find.text('Enter the paybill number (5 to 8 digits).'), findsOneWidget);
      expect(find.text('Up to 12 letters, numbers, spaces and dashes.'), findsOneWidget);
    });

    testWidgets('changing saved details: the keys may be left empty (the saved ones are kept)', (tester) async {
      await open(tester, PaymentOptions.fromJson(_answer(daraja: true, via: 'daraja', details: _tillDetails)));
      expect(tester.widget<EditableText>(find.descendant(of: find.byKey(const Key('daraja-shortcode')), matching: find.byType(EditableText))).controller.text, '174379');
      expect(find.textContaining('Saved one ends AbCd'), findsOneWidget);
      await tester.tap(find.byKey(const Key('daraja-save')));
      // A spinner and the approval dialog: nothing settles, so pump plainly.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Enter the Consumer'), findsNothing);
      expect(find.textContaining('Enter the Passkey'), findsNothing);
      // Valid: the administrator's approval is asked for next.
      expect(find.byType(Dialog), findsOneWidget);
    });
  });

  testWidgets('Payment Settings with Paystack off and no Paystack payouts: no payout form, only the choices', (tester) async {
    const credentials = PaystackCredentials(baseUrl: 'http://localhost/index.php', apiKey: 'k', currency: 'KES', defaultEmail: '');
    const status = ClientStatus(status: 'active', businessName: '', settlementType: '', bankCode: '', accountNumber: '',
        accountName: '', subaccountCode: '', isVerified: false, isOwner: true);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentPaymentCredentialsProvider.overrideWith((ref) async => credentials),
        currentClientStatusProvider.overrideWith((ref) async => status),
        freeTrialLimitsProvider.overrideWith((ref) async => false),
        paymentOptionsProvider.overrideWith((ref) async => PaymentOptions.fromJson(_answer(paystack: false, daraja: true, via: 'daraja', details: _tillDetails))),
      ],
      child: const MaterialApp(home: PaymentSettingsScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Payment Settings'), findsOneWidget);
    expect(find.byKey(const Key('payment-choices')), findsOneWidget);
    expect(find.byKey(const Key('paystack-off-note')), findsOneWidget);
    expect(find.text('Tell us where your sales should be paid out.'), findsNothing);
  });
}

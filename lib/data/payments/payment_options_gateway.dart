import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../domain/services/paystack_credentials_service.dart';
import 'platform_http_client.dart';

/// Settings > Payment Settings (2.1.16): how the shop takes M-Pesa prompts - through Paystack, through its OWN Safaricom
/// Daraja keys, or both with one chosen for the prompts. Kept on the shop's server (payment_options /
/// payment_options_save), so every till of the shop follows it; the cart and the lite till keep asking for a prompt the
/// same way and the server sends it the chosen way. The Daraja keys are sent once, when saved, and never come back.
final paymentOptionsGatewayProvider = Provider<PaymentOptionsGateway>((ref) => PaymentOptionsGateway());

/// The shop's choices, fresh from its server; null when this device is not registered with the server yet. Invalidated
/// when they are saved.
final paymentOptionsProvider = FutureProvider<PaymentOptions?>((ref) async {
  final credentials = await ref.watch(paystackCredentialsServiceProvider).load();
  if (!credentials.isConfigured) return null;
  return ref.watch(paymentOptionsGatewayProvider).load(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey);
});

/// The shop's Daraja details as its server shows them: never the keys, only the last 4 characters of the consumer key.
class DarajaDetails {
  const DarajaDetails({
    this.configured = false,
    this.environment,
    this.type,
    this.shortcode,
    this.party,
    this.account,
    this.keyHint,
    this.checkedAt,
  });

  final bool configured;

  /// 'live' or 'sandbox'.
  final String? environment;

  /// 'till' (Buy Goods) or 'paybill'.
  final String? type;

  /// For a till: the store (head office) number Safaricom gave it. For a paybill: the paybill number.
  final String? shortcode;

  /// The till number customers pay (a till only).
  final String? party;

  /// A paybill's account number; null: each sale's own number.
  final String? account;
  final String? keyHint;
  final DateTime? checkedAt;

  bool get isPaybill => type == 'paybill';

  factory DarajaDetails.fromJson(Object? json) {
    if (json is! Map) return const DarajaDetails();
    String? text(String key) {
      final value = json[key];
      return value is String && value.trim().isNotEmpty ? value.trim() : null;
    }

    return DarajaDetails(
      configured: json['configured'] == true,
      environment: text('environment'),
      type: text('type'),
      shortcode: text('shortcode'),
      party: text('party'),
      account: text('account'),
      keyHint: text('key_hint'),
      checkedAt: DateTime.tryParse(text('checked_at') ?? ''),
    );
  }
}

class PaymentOptions {
  const PaymentOptions({
    this.paystackEnabled = true,
    this.darajaEnabled = false,
    this.promptVia = 'paystack',
    this.daraja = const DarajaDetails(),
  });

  final bool paystackEnabled;
  final bool darajaEnabled;

  /// Which one sends the M-Pesa prompts: 'paystack', 'daraja', or null when both are off.
  final String? promptVia;
  final DarajaDetails daraja;

  factory PaymentOptions.fromJson(Map<String, dynamic> json) {
    final via = json['prompt_via'];
    return PaymentOptions(
      paystackEnabled: json['paystack_enabled'] != false,
      darajaEnabled: json['daraja_enabled'] == true,
      promptVia: via == 'paystack' || via == 'daraja' ? via as String : null,
      daraja: DarajaDetails.fromJson(json['daraja']),
    );
  }
}

/// What the owner typed in the Daraja form. An empty key keeps the one already saved.
class DarajaEntry {
  const DarajaEntry({
    required this.environment,
    required this.type,
    required this.shortcode,
    this.party = '',
    this.account = '',
    this.consumerKey = '',
    this.consumerSecret = '',
    this.passkey = '',
  });

  final String environment;
  final String type;
  final String shortcode;
  final String party;
  final String account;
  final String consumerKey;
  final String consumerSecret;
  final String passkey;

  Map<String, dynamic> toJson() => {
    'environment': environment,
    'type': type,
    'shortcode': shortcode.trim(),
    'party': type == 'till' ? party.trim() : '',
    'account': type == 'paybill' ? account.trim() : '',
    'consumer_key': consumerKey.trim(),
    'consumer_secret': consumerSecret.trim(),
    'passkey': passkey.trim(),
  };
}

class PaymentOptionsGateway {
  PaymentOptionsGateway([http.Client? client]) : _client = client ?? http.Client();

  final http.Client _client;

  /// Throws [PaystackException] (with words to show) or [PaystackOfflineException].
  Future<PaymentOptions> load({required String baseUrl, required String apiKey}) async {
    try {
      final response = await platformRequest(_client, 'GET', 'payment_options', baseUrl, apiKey: apiKey);
      return PaymentOptions.fromJson(response);
    } on PaystackException catch (e) {
      throw _older(e);
    }
  }

  /// Saves the owner's choices; only the shop's main device in the installed app may (the server refuses any other).
  /// New Daraja details are tried with Safaricom by the server before they are kept.
  Future<PaymentOptions> save({
    required String baseUrl,
    required String apiKey,
    bool? paystackEnabled,
    bool? darajaEnabled,
    String? promptVia,
    DarajaEntry? daraja,
    bool forgetDaraja = false,
  }) async {
    try {
      final response = await platformRequest(
        _client,
        'POST',
        'payment_options_save',
        baseUrl,
        apiKey: apiKey,
        // Safaricom is asked to check new keys before they are kept, which can take a while.
        timeout: const Duration(seconds: 45),
        body: {
          'paystack_enabled': ?paystackEnabled,
          'daraja_enabled': ?darajaEnabled,
          'prompt_via': ?promptVia,
          if (daraja != null) 'daraja': daraja.toJson(),
          if (forgetDaraja) 'daraja_forget': true,
        },
      );
      if (response['success'] != true) {
        throw PaystackException(platformResponseMessage(response, 'The payment settings were not saved.'));
      }
      return PaymentOptions.fromJson(response);
    } on PaystackException catch (e) {
      throw _older(e);
    }
  }

  /// A shop server from before 2.1.16 does not know these actions.
  static PaystackException _older(PaystackException e) => e.statusCode == 404
      ? const PaystackException('The shop\'s server does not offer these payment choices yet. Try again later.', statusCode: 404)
      : e;
}

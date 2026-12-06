import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexapos_mobile/core/cart_shortcuts.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, Sale, User;
import 'package:nexapos_mobile/data/payments/payment_inbox_gateway.dart';
import 'package:nexapos_mobile/data/payments/platform_http_client.dart';
import 'package:nexapos_mobile/data/payments/wifi_till_gateway.dart';
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/prescription.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/repositories/product_repository.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/till_sale_service.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';

/// "Pochi/Buy Goods/Paybill" in the cart: the customer paid the shop's own till or paybill. The cart lists the payments the shop
/// phone passed on (unused ones, the one equal to the total marked), a tap puts the code in the box, and Complete Sale hands
/// it to TillSaleService - which says done (receipt), "ask first" (a bigger payment, an unread amount) or no (said plainly).
class _Session extends SessionNotifier {
  @override
  User? build() => const User(
        id: 'cashier-1',
        role: UserRole.cashier,
        name: 'Cashier',
        username: 'cashier',
        passwordHash: 'irrelevant-for-this-test',
        status: 'active',
      );
}

class _NoopProductRepository implements ProductRepository {
  const _NoopProductRepository();
  @override
  Future<Product?> findByBarcode(String barcode) async => null;
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName} was not expected');
}

class _Credentials implements PaystackCredentialsService {
  _Credentials(this.connected);
  final bool connected;
  @override
  Future<PaystackCredentials> load() async => PaystackCredentials(
        baseUrl: connected ? 'https://sync.test/index.php' : '',
        apiKey: connected ? 'device-key' : '',
        currency: 'KES',
        defaultEmail: 'x@y.z',
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The shop's list of payments: [lists] counts how often it was asked.
class _Inbox extends PaymentInboxGateway {
  _Inbox(this.payments, {this.phoneCount = 1, this.offline = false});
  List<TillPayment> payments;
  int phoneCount;
  bool offline;
  int lists = 0;
  final archived = <String>[];
  Object? archiveFails;

  @override
  Future<({List<TillPayment> payments, int phones})> list({required String baseUrl, required String apiKey, int hours = 24}) async {
    lists++;
    if (offline) throw const PaystackOfflineException();
    return (payments: payments, phones: phoneCount);
  }

  @override
  Future<TillPayment> archive({required String baseUrl, required String apiKey, required String code, bool archived = true}) async {
    if (archiveFails != null) throw archiveFails!;
    this.archived.add(code);
    final payment = payments.firstWhere((p) => p.code == code);
    payments = [for (final p in payments) if (p.code != code) p];
    return TillPayment(code: payment.code, messageReceived: true, amount: payment.amount, archivedAt: DateTime.utc(2026, 11, 18));
  }
}

class _Till implements TillSaleService {
  final calls = <({String code, bool acceptAmount, int items})>[];

  /// The cash part each call was given (null: the till payment was to cover the whole sale).
  final cash = <int?>[];

  /// The amounts of the listed payments each call was given.
  final known = <Map<String, Money>>[];
  List<TillSaleOutcome> answers = [];

  @override
  Future<TillSaleOutcome> complete({
    required List<CartItem> cart,
    required Money discount,
    required String saleType,
    required String userId,
    required String typedCode,
    bool acceptAmount = false,
    Money? cashReceived,
    Map<String, Money> knownAmounts = const {},
    Prescription? prescription,
  }) async {
    calls.add((code: typedCode, acceptAmount: acceptAmount, items: cart.length));
    cash.add(cashReceived?.cents);
    known.add(knownAmounts);
    return answers.removeAt(0);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TillPayment received(String code, int cents, String payer, {bool used = false, Duration? ago}) => TillPayment(
      code: code,
      messageReceived: true,
      amount: Money(cents),
      payerName: payer,
      paidAtText: '18/11/26 1:05 PM',
      receivedAt: ago == null ? null : DateTime.now().toUtc().subtract(ago),
      usedOnSaleNumber: used ? 'N-1' : null,
    );

Sale soldFor(int cents) => Sale(
      id: 'sale-1',
      saleNumber: 'ABC-1',
      userId: 'cashier-1',
      customerName: 'Walk-in customer',
      saleType: 'retail',
      paymentMethod: 'mpesa_manual',
      subtotal: Money(cents),
      discount: const Money.zero(),
      total: Money(cents),
      status: 'paid',
      createdAt: DateTime(2026, 11, 18, 13, 5),
    );

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Inbox inbox;
  late _Till till;

  /// The cart with 2 x 50.00 (total 100.00) and Pochi/Buy Goods/Paybill chosen.
  Future<void> pumpCart(
    WidgetTester tester, {
    List<TillPayment>? payments,
    int phones = 1,
    bool offline = false,
    bool connected = true,
    List<TillSaleOutcome> answers = const [],
    WifiTillGateway? wifi,
  }) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    inbox = _Inbox(payments ??
        [
          received('NEW1PAYM3N', 61000, 'JACINTA OMWENGA'),
          received('USED1PAYM3', 10000, 'ALREADY USED', used: true),
          const TillPayment(code: 'TYP3DCODE1', messageReceived: false, usedOnSaleNumber: 'N-2'),
          received('EX4CT10000', 10000, 'EXACT PAYER'),
        ], phoneCount: phones, offline: offline);
    till = _Till()..answers = [...answers];
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        appDatabaseProvider.overrideWithValue(db),
        allProductsProvider.overrideWith((ref) async => []),
        productRepositoryProvider.overrideWithValue(const _NoopProductRepository()),
        paystackCredentialsServiceProvider.overrideWithValue(_Credentials(connected)),
        paymentInboxGatewayProvider.overrideWithValue(inbox),
        tillSaleServiceProvider.overrideWithValue(till),
        // No device of the shop receives over the Wi-Fi unless the test says so.
        wifiTillGatewayProvider.overrideWithValue(wifi ?? WifiTillGateway.none()),
      ],
    );
    addTearDown(container.dispose);
    container.read(cartProvider.notifier).addManualItem(name: 'Loose sugar', quantity: 2, price: const Money(5000));
    container.read(cartProvider.notifier).setPaymentMethod('mpesa_manual');
    final router = GoRouter(
      initialLocation: '/cart',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('Dashboard home'))),
        GoRoute(path: '/cart', builder: (_, _) => const CartScreen()),
        GoRoute(path: '/receipt/:id', builder: (_, state) => Scaffold(body: Text('Receipt ${state.pathParameters['id']}'))),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => CallbackShortcuts(bindings: CartShortcuts.bindings, child: child!),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String codeTyped(WidgetTester tester) => tester.widget<TextField>(find.byKey(const Key('till-code'))).controller!.text;

  testWidgets('the cart offers Pochi/Buy Goods/Paybill next to Cash and M-Pesa', (tester) async {
    await pumpCart(tester);
    expect(find.widgetWithText(ChoiceChip, 'Pochi/Buy Goods/Paybill'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Cash'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'M-Pesa'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Complete Sale'), findsOneWidget);
  });

  testWidgets('only the payment of the sale total is shown; other amounts only when asked for; used or unarrived never', (tester) async {
    await pumpCart(tester);
    expect(find.byKey(const Key('till-payment-EX4CT10000')), findsOneWidget);
    final exact = find.byKey(const Key('till-payment-EX4CT10000'));
    expect(find.descendant(of: exact, matching: find.textContaining('the sale total', findRichText: true)), findsOneWidget);
    expect(find.byKey(const Key('till-payment-NEW1PAYM3N')), findsNothing, reason: 'another amount is not suggested');
    expect(find.text('Paid a different amount, or in two or more payments? Show the other payments (1)'), findsOneWidget);
    expect(till.calls, isEmpty, reason: 'a payment with no arrival time never completes a sale by itself');
    await tester.tap(find.byKey(const Key('till-others')));
    await tester.pump();
    expect(find.byKey(const Key('till-payment-NEW1PAYM3N')), findsOneWidget);
    expect(find.text('Payments of other amounts:'), findsOneWidget);
    expect(find.text('JACINTA OMWENGA'), findsOneWidget);
    expect(find.text('KES 610.00'), findsOneWidget);
    final other = find.byKey(const Key('till-payment-NEW1PAYM3N'));
    expect(find.descendant(of: other, matching: find.textContaining('the sale total', findRichText: true)), findsNothing);
    expect(find.byKey(const Key('till-payment-USED1PAYM3')), findsNothing, reason: 'used on another sale');
    expect(find.byKey(const Key('till-payment-TYP3DCODE1')), findsNothing, reason: 'no message arrived for it');
    await tester.tap(find.byKey(const Key('till-others')));
    await tester.pump();
    expect(find.byKey(const Key('till-payment-NEW1PAYM3N')), findsNothing, reason: 'hidden again');
  });

  testWidgets('the ONLY new payment of the sale total completes the sale by itself and shows the receipt', (tester) async {
    till.answers = [];
    await pumpCart(tester, payments: [
      received('AUT0PAYM3N', 10000, 'NEW PAYER', ago: const Duration(minutes: 1)),
      received('NEW1PAYM3N', 61000, 'JACINTA OMWENGA', ago: Duration.zero),
    ], answers: [TillSaleDone(soldFor(10000), [received('AUT0PAYM3N', 10000, 'NEW PAYER')])]);
    expect(till.calls.single, (code: 'AUT0PAYM3N', acceptAmount: false, items: 1));
    expect(find.text('Receipt sale-1'), findsOneWidget);
    expect(container.read(cartProvider).isEmpty, isTrue);
  });

  testWidgets('two payments of the sale total: the cashier chooses; nothing is completed by itself', (tester) async {
    await pumpCart(tester, payments: [
      received('TW0PAYM3NA', 10000, 'FIRST PAYER', ago: Duration.zero),
      received('TW0PAYM3NB', 10000, 'SECOND PAYER', ago: const Duration(minutes: 2)),
    ], answers: [TillSaleDone(soldFor(10000), [received('TW0PAYM3NB', 10000, 'SECOND PAYER')])]);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(till.calls, isEmpty);
    expect(find.byKey(const Key('till-choose')), findsOneWidget);
    expect(find.textContaining('2 payments of KES 100.00 have arrived'), findsOneWidget);
    expect(find.byKey(const Key('till-payment-TW0PAYM3NA')), findsOneWidget);
    expect(find.byKey(const Key('till-payment-TW0PAYM3NB')), findsOneWidget);
    await tester.tap(find.byKey(const Key('till-payment-TW0PAYM3NB')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(till.calls.single.code, 'TW0PAYM3NB');
    expect(find.text('Receipt sale-1'), findsOneWidget);
  });

  testWidgets("a lone payment over 10 minutes old is only suggested: it may be an earlier customer's", (tester) async {
    await pumpCart(tester, payments: [received('0LDPAYM3NT', 10000, 'EARLIER PAYER', ago: const Duration(minutes: 20))]);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(till.calls, isEmpty);
    expect(find.byKey(const Key('till-older')), findsOneWidget);
    expect(find.textContaining('arrived more than 10 minutes ago'), findsOneWidget);
    expect(find.byKey(const Key('till-payment-0LDPAYM3NT')), findsOneWidget);
  });

  testWidgets('a payment that arrives while the cart waits completes the sale on the next refresh', (tester) async {
    await pumpCart(tester, payments: const [], answers: [TillSaleDone(soldFor(10000), [received('LAT3ARR1VE', 10000, 'LATE PAYER')])]);
    expect(find.byKey(const Key('till-waiting')), findsOneWidget);
    expect(find.textContaining('Waiting for a payment of KES 100.00'), findsOneWidget);
    inbox.payments = [received('LAT3ARR1VE', 10000, 'LATE PAYER', ago: Duration.zero)];
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(till.calls.single.code, 'LAT3ARR1VE');
    expect(find.text('Receipt sale-1'), findsOneWidget);
  });

  testWidgets('a change to the total that makes a new payment fit completes the sale', (tester) async {
    await pumpCart(tester, payments: [received('D1SCOUNT90', 9000, 'DISCOUNT PAYER', ago: Duration.zero)],
        answers: [TillSaleDone(soldFor(9000), [received('D1SCOUNT90', 9000, 'DISCOUNT PAYER')])]);
    expect(till.calls, isEmpty, reason: '90.00 does not fit a sale of 100.00');
    await tester.enterText(find.widgetWithText(TextField, 'Discount'), '10');
    await tester.pumpAndSettle();
    expect(till.calls.single.code, 'D1SCOUNT90');
    expect(find.text('Receipt sale-1'), findsOneWidget);
  });

  testWidgets('a refused automatic try is said once and not repeated every refresh', (tester) async {
    await pumpCart(tester, payments: [received('R3FUS3DPAY', 10000, 'TAKEN PAYER', ago: Duration.zero)],
        answers: [const TillSaleRefused('This M-Pesa code was already used on sale ABC-1.', refreshList: true)]);
    expect(till.calls, hasLength(1));
    expect(find.text('This M-Pesa code was already used on sale ABC-1.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(till.calls, hasLength(1), reason: 'the same payment is not tried again by itself');
    // even once the cashier empties the code box, that payment is not tried again by itself
    await tester.enterText(find.byKey(const Key('till-code')), '');
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(till.calls, hasLength(1), reason: 'an emptied box does not start the refused payment again');
    expect(container.read(cartProvider).isEmpty, isFalse, reason: 'nothing was sold');
  });

  testWidgets('a code the cashier typed is left alone: nothing is completed by itself', (tester) async {
    await pumpCart(tester, payments: const []);
    await tester.enterText(find.byKey(const Key('till-code')), 'MYC0DE1234');
    inbox.payments = [received('N3WFITT1NG', 10000, 'NEW PAYER', ago: Duration.zero)];
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(till.calls, isEmpty);
    expect(codeTyped(tester), 'MYC0DE1234');
  });

  testWidgets('tapping a payment puts its code in the box', (tester) async {
    await pumpCart(tester);
    expect(codeTyped(tester), '');
    await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
    await tester.pump();
    expect(codeTyped(tester), 'EX4CT10000');
  });

  testWidgets('Complete Sale hands the code and the cart over, then shows the receipt', (tester) async {
    await pumpCart(tester);
    till.answers = [TillSaleDone(soldFor(10000), [received('EX4CT10000', 10000, 'EXACT PAYER')])];
    await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(till.calls.single, (code: 'EX4CT10000', acceptAmount: false, items: 1));
    expect(find.text('Receipt sale-1'), findsOneWidget);
    expect(container.read(cartProvider).isEmpty, isTrue, reason: 'the sale is done, the cart is empty');
    expect(find.textContaining('Give back'), findsNothing);
  });

  testWidgets('a typed code goes as typed (the service cleans it up)', (tester) async {
    await pumpCart(tester);
    till.answers = [const TillSaleRefused('No M-Pesa payment with this code has reached the shop yet.', refreshList: true)];
    await tester.enterText(find.byKey(const Key('till-code')), 'ukh3 r3nltu');
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(till.calls.single.code, 'ukh3 r3nltu');
  });

  testWidgets('a bigger payment is asked about; Complete the sale tries again accepting it, and says what to give back', (tester) async {
    await pumpCart(tester);
    till.answers = [
      const TillSaleNeedsConfirmation(paid: Money(61000), total: Money(10000)),
      TillSaleDone(soldFor(10000), [received('NEW1PAYM3N', 61000, 'JACINTA OMWENGA')]),
    ];
    await tester.tap(find.byKey(const Key('till-others')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('till-payment-NEW1PAYM3N')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('The customer paid more'), findsOneWidget);
    expect(find.textContaining('paid KES 610.00 for a sale of KES 100.00'), findsOneWidget);
    expect(find.textContaining('Give back KES 510.00 in cash'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Complete the sale'));
    await tester.pumpAndSettle();
    expect(till.calls.map((c) => c.acceptAmount), [false, true]);
    expect(find.text('Receipt sale-1'), findsOneWidget);
    expect(find.text('The customer paid KES 610.00. Give back KES 510.00 in cash.'), findsOneWidget, reason: 'said again on the receipt');
  });

  testWidgets('Cancel on that question sells nothing', (tester) async {
    await pumpCart(tester);
    till.answers = [const TillSaleNeedsConfirmation(paid: null, total: Money(10000))];
    await tester.enterText(find.byKey(const Key('till-code')), 'UNR3ADABL1');
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('Amount not read'), findsOneWidget);
    expect(find.textContaining('Did the customer pay at least KES 100.00?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(till.calls, hasLength(1));
    expect(container.read(cartProvider).isEmpty, isFalse, reason: 'the sale is still in the cart');
    expect(find.text('Receipt sale-1'), findsNothing);
  });

  testWidgets('a refusal is said, nothing is sold, and when the payments changed the list is loaded again', (tester) async {
    await pumpCart(tester);
    final before = inbox.lists;
    till.answers = [const TillSaleRefused('This M-Pesa code was already used on sale ABC-1.', refreshList: true)];
    await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('This M-Pesa code was already used on sale ABC-1.'), findsOneWidget);
    expect(container.read(cartProvider).isEmpty, isFalse);
    expect(inbox.lists, greaterThan(before));
  });

  testWidgets('F9 completes a till sale too', (tester) async {
    await pumpCart(tester);
    till.answers = [TillSaleDone(soldFor(10000), [received('EX4CT10000', 10000, 'EXACT PAYER')])];
    await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();
    expect(till.calls.single.code, 'EX4CT10000');
    expect(find.text('Receipt sale-1'), findsOneWidget);
  });

  testWidgets('the list refreshes by itself, and with Refresh', (tester) async {
    await pumpCart(tester);
    final first = inbox.lists;
    inbox.payments = [received('LAT3PAYM3N', 10000, 'LATE PAYER')];
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(inbox.lists, greaterThan(first));
    expect(find.text('LATE PAYER'), findsOneWidget);
    final second = inbox.lists;
    await tester.tap(find.byKey(const Key('till-refresh')));
    await tester.pump();
    expect(inbox.lists, greaterThan(second));
  });

  testWidgets('an archived payment is not suggested', (tester) async {
    await pumpCart(tester, payments: [
      received('NEW1PAYM3N', 61000, 'JACINTA OMWENGA'),
      TillPayment(code: 'ARCH1VED11', messageReceived: true, amount: const Money(10000), payerName: 'OLD PAYER', archivedAt: DateTime.utc(2026, 11, 18)),
    ]);
    expect(find.byKey(const Key('till-payment-ARCH1VED11')), findsNothing, reason: 'not even as the sale total');
    expect(find.byKey(const Key('till-waiting')), findsOneWidget, reason: 'nothing of 100.00 left to suggest');
    await tester.tap(find.byKey(const Key('till-others')));
    await tester.pump();
    expect(find.byKey(const Key('till-payment-NEW1PAYM3N')), findsOneWidget);
    expect(find.byKey(const Key('till-payment-ARCH1VED11')), findsNothing);
  });

  testWidgets('swiping a payment from right to left asks first; Archive archives it and it is no longer suggested', (tester) async {
    await pumpCart(tester);
    await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
    await tester.pump();
    expect(codeTyped(tester), 'EX4CT10000');
    await tester.drag(find.byKey(const Key('till-payment-EX4CT10000')), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('Archive this payment?'), findsOneWidget);
    expect(find.textContaining('Are you sure you want to archive this payment?'), findsOneWidget);
    expect(find.textContaining('EXACT PAYER, KES 100.00, EX4CT10000'), findsOneWidget);
    expect(inbox.archived, isEmpty, reason: 'nothing happens before the answer');
    await tester.tap(find.widgetWithText(FilledButton, 'Archive'));
    await tester.pumpAndSettle();
    expect(inbox.archived, ['EX4CT10000']);
    expect(find.byKey(const Key('till-payment-EX4CT10000')), findsNothing);
    expect(find.text('Paid a different amount, or in two or more payments? Show the other payments (1)'), findsOneWidget, reason: 'the others stay');
    expect(find.textContaining('Archived: EXACT PAYER'), findsOneWidget);
    expect(codeTyped(tester), '', reason: 'the code of the archived payment is taken out of the box');
  });

  testWidgets('Cancel keeps the payment where it was', (tester) async {
    await pumpCart(tester);
    await tester.drag(find.byKey(const Key('till-payment-EX4CT10000')), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(inbox.archived, isEmpty);
    expect(find.byKey(const Key('till-payment-EX4CT10000')), findsOneWidget);
  });

  testWidgets('a swipe the other way (left to right) does nothing', (tester) async {
    await pumpCart(tester);
    await tester.drag(find.byKey(const Key('till-payment-EX4CT10000')), const Offset(600, 0));
    await tester.pumpAndSettle();
    expect(find.text('Archive this payment?'), findsNothing);
    expect(find.byKey(const Key('till-payment-EX4CT10000')), findsOneWidget);
  });

  testWidgets('when the shop cannot be reached the payment stays, and it is said', (tester) async {
    await pumpCart(tester);
    inbox.archiveFails = const PaystackOfflineException();
    await tester.drag(find.byKey(const Key('till-payment-EX4CT10000')), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Archive'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('till-payment-EX4CT10000')), findsOneWidget);
    expect(find.textContaining('could not be archived'), findsOneWidget);
  });

  group('cash fell short: the rest paid to the till or paybill', () {
    /// Cash chosen and [typed] typed as the cash received (the sale is 100.00), the cursor still in the cash box.
    Future<void> shortCash(WidgetTester tester, String typed) async {
      await tester.tap(find.widgetWithText(ChoiceChip, 'Cash'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Cash received (optional)'), typed);
      await tester.pumpAndSettle();
    }

    testWidgets('the M-Pesa prompt stays the first choice for the rest; Till/Paybill is offered next to it', (tester) async {
      await pumpCart(tester, payments: const []);
      await shortCash(tester, '40');
      expect(find.text('How does the customer pay the rest (KES 60.00)?'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.byKey(const Key('rest-prompt'))).selected, isTrue);
      expect(find.byKey(const Key('mpesa-phone-split')), findsOneWidget);
      expect(find.text('Send M-Pesa prompt for KES 60.00'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Complete Sale')).onPressed, isNull,
          reason: 'with the prompt chosen, the rest is taken by sending the prompt, not by Complete Sale');
    });

    testWidgets('Till/Paybill: the ONE new payment of the rest completes the split sale by itself', (tester) async {
      await pumpCart(tester, payments: [
        received('R3STPAY000', 6000, 'REST PAYER', ago: Duration.zero),
        // a payment of the whole 100.00 that is too old to complete the sale by itself before Cash is chosen
        received('WH0LEPAY00', 10000, 'WHOLE PAYER', ago: const Duration(minutes: 30)),
      ], answers: [TillSaleDone(soldFor(10000), [received('R3STPAY000', 6000, 'REST PAYER')])]);
      await shortCash(tester, '40');
      expect(till.calls, isEmpty);
      await tester.tap(find.byKey(const Key('rest-till')));
      await tester.pumpAndSettle();
      expect(till.calls.single.code, 'R3STPAY000', reason: 'the payment of the 60.00 still owed, not of the whole 100.00');
      expect(till.cash.single, 4000, reason: 'the cash part goes with it');
      expect(find.text('Receipt sale-1'), findsOneWidget);
      expect(container.read(cartProvider).isEmpty, isTrue);
    });

    testWidgets('two payments of the rest: tap the customer\'s one, then Complete Sale', (tester) async {
      await pumpCart(tester, payments: [
        received('TW0R3STAAA', 6000, 'FIRST PAYER', ago: Duration.zero),
        received('TW0R3STBBB', 6000, 'SECOND PAYER', ago: Duration.zero),
      ], answers: [TillSaleDone(soldFor(10000), [received('TW0R3STBBB', 6000, 'SECOND PAYER')])]);
      await shortCash(tester, '40');
      await tester.tap(find.byKey(const Key('rest-till')));
      await tester.pumpAndSettle();
      expect(till.calls, isEmpty);
      expect(find.textContaining('2 payments of KES 60.00 have arrived'), findsOneWidget);
      await tester.tap(find.byKey(const Key('till-payment-TW0R3STBBB')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
      await tester.pumpAndSettle();
      expect(till.calls.single.code, 'TW0R3STBBB');
      expect(till.cash.single, 4000);
      expect(find.text('Receipt sale-1'), findsOneWidget);
    });

    testWidgets('F9 completes the split sale too', (tester) async {
      await pumpCart(tester, payments: [received('F9R3STPAY0', 6000, 'OLD PAYER', ago: const Duration(minutes: 30))],
          answers: [TillSaleDone(soldFor(10000), [received('F9R3STPAY0', 6000, 'OLD PAYER')])]);
      await shortCash(tester, '40');
      await tester.tap(find.byKey(const Key('rest-till')));
      await tester.pumpAndSettle();
      expect(till.calls, isEmpty, reason: 'an older payment is only suggested');
      await tester.tap(find.byKey(const Key('till-payment-F9R3STPAY0')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f9);
      await tester.pumpAndSettle();
      expect(till.calls.single.code, 'F9R3STPAY0');
      expect(till.cash.single, 4000);
    });

    testWidgets('nothing completes by itself while the cash is still being typed', (tester) async {
      await pumpCart(tester, payments: [received('SEVENTY000', 7000, 'SEVENTY PAYER', ago: Duration.zero)],
          answers: [TillSaleDone(soldFor(10000), [received('SEVENTY000', 7000, 'SEVENTY PAYER')])]);
      await shortCash(tester, '40');
      await tester.tap(find.byKey(const Key('rest-till')));
      await tester.pumpAndSettle();
      expect(till.calls, isEmpty, reason: '70.00 does not fit the 60.00 still owed');
      // back in the cash box: 30 typed, so 70.00 is owed - but the cashier may still be typing (3 of 300, say)
      await tester.enterText(find.widgetWithText(TextField, 'Cash received (optional)'), '30');
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(till.calls, isEmpty, reason: 'not while the cursor is in the cash box');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(till.calls.single.code, 'SEVENTY000');
      expect(till.cash.single, 3000);
    });

    testWidgets('a bigger payment towards the rest is asked about in words about what is still owed', (tester) async {
      await pumpCart(tester, payments: const [], answers: [
        const TillSaleNeedsConfirmation(paid: Money(10000), total: Money(6000), split: true),
        TillSaleDone(soldFor(10000), [received('B1GG3RPAY0', 10000, 'BIG PAYER')]),
      ]);
      await shortCash(tester, '40');
      await tester.tap(find.byKey(const Key('rest-till')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('till-code')), 'B1GG3RPAY0');
      await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
      await tester.pumpAndSettle();
      expect(find.textContaining('paid KES 100.00 towards the KES 60.00 still owed'), findsOneWidget);
      expect(find.textContaining('Give back KES 40.00 in cash'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Complete the sale'));
      await tester.pumpAndSettle();
      expect(till.calls.map((c) => c.acceptAmount), [false, true]);
      expect(till.cash, [4000, 4000], reason: 'the cash part goes with the second try too');
    });
  });

  testWidgets('no shop phone, no internet, or a device not connected: said plainly, and the code can still be typed', (tester) async {
    await pumpCart(tester, payments: const [], phones: 0);
    expect(find.byKey(const Key('till-no-phone')), findsOneWidget);
    expect(find.byKey(const Key('till-code')), findsOneWidget);
  });

  testWidgets('no internet is said plainly', (tester) async {
    await pumpCart(tester, offline: true);
    expect(find.textContaining('No internet'), findsOneWidget);
    expect(find.byKey(const Key('till-problem')), findsOneWidget);
  });

  testWidgets("no internet, but the till phone's messages reach the shop over the Wi-Fi: listed, and the sale completes", (tester) async {
    final wifiInbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
    await wifiInbox.ingest('UKJ7WIFI0A Confirmed. You have received Ksh100.00 from WIFI PAYER 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA');
    await pumpCart(
      tester,
      offline: true,
      wifi: WifiTillGateway(ownInbox: () => wifiInbox, ask: (_) async => null, peerKnown: () => false),
      answers: [const TillSaleRefused('stop here')],
    );
    expect(find.byKey(const Key('till-problem')), findsNothing);
    expect(find.byKey(const Key('till-wifi-only')), findsOneWidget);
    expect(find.textContaining('WIFI PAYER'), findsOneWidget);
    expect(find.textContaining('via Wi-Fi'), findsOneWidget);
    // The one new payment of the sale total completes the sale by itself, as one from the shop server does.
    expect(till.calls.single.code, 'UKJ7WIFI0A');
  });

  testWidgets('a payment the Wi-Fi device flagged (it may be made up) is marked, and never completes a sale by itself',
      (tester) async {
    const phone = WifiTillSource(kind: 'key', agent: 'iPhone', address: '192.168.1.23');
    const laptop = WifiTillSource(kind: 'key', agent: 'curl', address: '192.168.1.40');
    final wifiInbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
    // The shop server confirmed one of the till phone's messages: the iPhone's way is learnt.
    await wifiInbox.ingest('UKJ7WIFI0B Confirmed. You have received Ksh5.00 from A B 0712345678 on 6/12/26 at 10:00 AM',
        sender: 'MPESA', source: phone);
    await wifiInbox.compareWithServer(
        [(code: 'UKJ7WIFI0B', messageReceived: true, amountCents: 500, at: DateTime.now().toUtc())]);
    await wifiInbox.ingest('UKJ7WIFI0A Confirmed. You have received Ksh100.00 from WIFI PAYER 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA', source: laptop);
    await pumpCart(
      tester,
      offline: true,
      wifi: WifiTillGateway(ownInbox: () => wifiInbox, ask: (_) async => null, peerKnown: () => false),
    );
    final tile = find.byKey(const Key('till-payment-UKJ7WIFI0A'));
    expect(tile, findsOneWidget);
    expect(
      find.descendant(
        of: tile,
        matching: find.textContaining("Check it: not sent the till phone's usual way", findRichText: true),
      ),
      findsOneWidget,
    );
    expect(till.calls, isEmpty, reason: 'the cashier sees why and decides');
  });

  testWidgets('online, a payment that only reached the Wi-Fi is listed too; one the Wi-Fi says is used is not', (tester) async {
    final wifiInbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage());
    await wifiInbox.ingest('UKJ7WIFI0A Confirmed. You have received Ksh70.00 from WIFI ONLY 0712345678 on 6/12/26 at 10:15 AM',
        sender: 'MPESA');
    await wifiInbox.ingest('NEW1PAYM3N Confirmed. You have received Ksh610.00 from JACINTA OMWENGA 0712345678 on 6/12/26 at 10:16 AM',
        sender: 'MPESA');
    await wifiInbox.claim(
        code: 'NEW1PAYM3N', saleId: '11111111-1111-4111-8111-111111111111', saleNumber: 'W-1', amountCents: 61000);
    await pumpCart(tester, wifi: WifiTillGateway(ownInbox: () => wifiInbox, ask: (_) async => null, peerKnown: () => false));
    expect(find.byKey(const Key('till-wifi-only')), findsNothing);
    await tester.tap(find.byKey(const Key('till-others')));
    await tester.pumpAndSettle();
    expect(find.textContaining('WIFI ONLY'), findsOneWidget);
    expect(find.textContaining('JACINTA OMWENGA'), findsNothing, reason: 'used over the Wi-Fi while the server did not know yet');
  });

  group('the customer paid in two or more payments (60.00, then 40.00 for the 100.00 sale)', () {
    final parts = [
      received('SIXTY00001', 6000, 'FIRST PART'),
      received('FORTY00002', 4000, 'SECOND PART'),
      received('TWENTY0003', 2000, 'SOMEONE ELSE'),
      received('EX4CT10000', 10000, 'EXACT PAYER'),
    ];

    Card cardOf(WidgetTester tester, String code) => tester.widget<Card>(find.byKey(Key('till-payment-$code')));
    String picked(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('till-picked'))).data!;

    Future<void> showParts(WidgetTester tester) async {
      await pumpCart(tester, payments: parts);
      await tester.tap(find.byKey(const Key('till-others')));
      await tester.pump();
    }

    testWidgets('each part is tapped: both codes go in the box, both are marked, and what they add up to is shown',
        (tester) async {
      await showParts(tester);
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.pump();
      expect(codeTyped(tester), 'SIXTY00001');
      expect(picked(tester), contains('KES 40.00 still owed'));

      await tester.tap(find.byKey(const Key('till-payment-FORTY00002')));
      await tester.pump();
      expect(codeTyped(tester), 'SIXTY00001, FORTY00002');
      expect(picked(tester), 'Picked: KES 60.00 + KES 40.00 = KES 100.00 of KES 100.00. Paid in full: Complete Sale.');
      final scheme = Theme.of(tester.element(find.byKey(const Key('till-payment-SIXTY00001')))).colorScheme;
      expect(cardOf(tester, 'SIXTY00001').color, scheme.primaryContainer);
      expect(cardOf(tester, 'FORTY00002').color, scheme.primaryContainer);
      expect(cardOf(tester, 'TWENTY0003').color, isNull, reason: 'not picked');
    });

    testWidgets('a part tapped again is left out again', (tester) async {
      await showParts(tester);
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.tap(find.byKey(const Key('till-payment-FORTY00002')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.pump();
      expect(codeTyped(tester), 'FORTY00002');
    });

    testWidgets('a payment of the whole total is the whole payment: it replaces the parts', (tester) async {
      await showParts(tester);
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('till-payment-EX4CT10000')));
      await tester.pump();
      expect(codeTyped(tester), 'EX4CT10000');
      expect(find.byKey(const Key('till-picked')), findsNothing, reason: 'one payment of the total needs no sum');
      await tester.tap(find.byKey(const Key('till-payment-FORTY00002')));
      await tester.pump();
      expect(codeTyped(tester), 'FORTY00002', reason: 'and a part replaces a payment of the whole total');
    });

    testWidgets('more than the sale is shown as change to give back', (tester) async {
      await showParts(tester);
      for (final code in ['SIXTY00001', 'FORTY00002', 'TWENTY0003']) {
        await tester.tap(find.byKey(Key('till-payment-$code')));
      }
      await tester.pump();
      expect(picked(tester), contains('KES 20.00 more than the sale'));
    });

    testWidgets('a picked part stays in sight when the other amounts are hidden', (tester) async {
      await showParts(tester);
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('till-others')));
      await tester.pump();
      expect(find.byKey(const Key('till-payment-SIXTY00001')), findsOneWidget);
      expect(find.byKey(const Key('till-payment-FORTY00002')), findsNothing);
    });

    testWidgets('Complete Sale hands every code over with the amounts the list shows', (tester) async {
      await showParts(tester);
      till.answers = [
        TillSaleDone(soldFor(10000), [received('SIXTY00001', 6000, 'FIRST PART'), received('FORTY00002', 4000, 'SECOND PART')]),
      ];
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.tap(find.byKey(const Key('till-payment-FORTY00002')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
      await tester.pumpAndSettle();
      expect(till.calls.single.code, 'SIXTY00001, FORTY00002');
      expect(till.known.single['SIXTY00001'], const Money(6000));
      expect(till.known.single['FORTY00002'], const Money(4000));
      expect(find.text('Receipt sale-1'), findsOneWidget);
    });

    testWidgets('two payments that add up to more are asked about in words about both', (tester) async {
      await showParts(tester);
      till.answers = [const TillSaleNeedsConfirmation(paid: Money(12000), total: Money(10000), payments: 2)];
      await tester.tap(find.byKey(const Key('till-payment-SIXTY00001')));
      await tester.tap(find.byKey(const Key('till-payment-FORTY00002')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
      await tester.pumpAndSettle();
      expect(find.textContaining("The customer's 2 payments add up to KES 120.00"), findsOneWidget);
    });
  });

  testWidgets('a device not connected to the shop is said plainly', (tester) async {
    await pumpCart(tester, connected: false);
    expect(find.textContaining('not connected to the shop sync service'), findsOneWidget);
    expect(inbox.lists, 0, reason: 'nothing is asked without the shop\'s address and key');
  });
}

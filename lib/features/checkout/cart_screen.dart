import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/cart_shortcuts.dart';
import '../../core/utils/money.dart';
import '../../domain/entities/cart_item.dart';
import '../../domain/entities/prescription.dart';
import '../../domain/entities/product.dart';
import '../../domain/services/checkout_service.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/paystack_payment_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/till_sale_service.dart';
import '../dashboard/dashboard_screen.dart';
import '../licensing/free_trial.dart';
import '../../domain/entities/category.dart';
import '../products/products_screen.dart'
    show allProductsProvider, productFormCategoriesProvider;
import '../products/shelf_expiry.dart';
import '../products/stock_level.dart';
import 'add_item_actions.dart';
import 'cart_notifier.dart';
import 'cart_state.dart';
import 'held_sales_notifier.dart';
import 'held_sales_sheet.dart';
import 'paystack_waiting_screen.dart';
import '../../data/payments/payment_options_gateway.dart'
    show paymentOptionsProvider;
import 'prescription_dialog.dart';
import 'till_payments_panel.dart';

// IntaSend deliberately removed from here, not from CheckoutService/
// IntaSendPaymentService/IntaSendWaitingScreen - those stay, since a sale
// already recorded with paymentMethod 'intasend' (or still 'pending' from
// before this change) still needs to read/reconcile correctly. This map
// is the one and only place a cashier can newly choose it, so removing
// the entry here is the whole of "remove the option".
//
// 'paystack' is "M-Pesa": an M-Pesa prompt sent to the customer's phone (it was labelled "M-Pesa Prompt" until 2.1.2).
// 'mpesa_manual' is "Pochi/Buy Goods/Paybill" ("M-Pesa Till/Paybill" until 2.1.2): the customer paid the shop's own
// Pochi la Biashara, Buy Goods till or paybill, the cashier picks their payment (passed on by the shop phone) and the code
// is checked with the shop's server before the sale is saved (TillSaleService).
const _paymentMethodLabels = {
  'cash': 'Cash',
  'paystack': 'M-Pesa',
  'mpesa_manual': 'Pochi/Buy Goods/Paybill',
};

/// F8 goes round the payment methods in this order.
const _paymentCycle = ['cash', 'paystack', 'mpesa_manual'];

/// Safaricom's green, for M-Pesa (the owner, 2026-12-05: "make it green consistent with Safaricom colors").
const safaricomGreen = Color(0xFF43B02A);

/// The same green, darker: white writing on it, and green writing on a light background, stay easy to read.
const safaricomGreenDeep = Color(0xFF2E7D1D);

/// Chemist features: the one-tap discount on the sale screen (owner, 2026-12-07: "auto discount of 10%").
const quickDiscountPercent = 10;

/// From this width the sale screen is split in two, side by side: the shop's items (the search and the list) on the left,
/// the cart, totals, discount and payment on the right. Narrower (a phone), the items are on top and the cart under them.
const splitSaleScreenWidth = 840.0;

/// The sale screen (New Sale): the shop's items to pick from, and the cart with its checkout, on one screen. Cash completes
/// immediately through CheckoutService; paystack hands off to its own PaymentService and, on success, its own waiting
/// screen.
///
/// The owner, 2026-12-05: "I just click on new sale, I'm taken directly to cart and in the cart the screen splits into
/// two" - the search with the items under it on one side, the added items, totals and discounts on the other (until 2.1.2
/// New Sale was a separate list of items, and the cart a second screen).
class CartScreen extends ConsumerStatefulWidget {
  const CartScreen({super.key});

  @override
  ConsumerState<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends ConsumerState<CartScreen> {
  // Built here, not lazily: the cash and phone fields are only drawn for some payment methods, and a lazy controller
  // that was never drawn would first be created inside dispose(), where reading the cart is no longer allowed (this
  // crashed when a cart that came back with M-Pesa chosen was left without ever showing the cash field).
  final _discountController = TextEditingController();
  final _cashReceivedController = TextEditingController();
  final _phoneController = TextEditingController();
  final _searchController = TextEditingController();
  // Where the cursor goes when the payment method is chosen: the customer's M-Pesa number for the prompt, the cash
  // received for cash. Each is drawn for one method only, and the two are never on screen together.
  final _phoneFocus = FocusNode();
  final _cashFocus = FocusNode();
  // Pochi/Buy Goods/Paybill: the customer's M-Pesa code (tapped in the list, or typed), and the list itself.
  final _tillCodeController = TextEditingController();
  final _tillCodeFocus = FocusNode();
  final _tillPanelKey = GlobalKey<TillPaymentsPanelState>();
  String _query = '';
  bool _submitting = false;

  // Chemist features: the prescription last entered and the cart it was entered for - offered again only for that very
  // cart (a payment tried again), never for another customer's.
  Prescription? _lastPrescription;
  List<CartItem>? _lastPrescriptionCart;
  bool _askingPrescription = false;
  // The search stays at the top while the cart scrolls under it. A product already in the cart, picked in the search, is
  // shown in the cart instead of being added again: its line is brought into sight, marked for a moment, and given the
  // cursor (on its +). These find each product's line and its + button.
  final _searchFocus = FocusNode();
  final _cartScroll = ScrollController();
  final _lineKeys = <String, GlobalKey>{};
  final _linePlusFocus = <String, FocusNode>{};
  String? _shownProductId;
  Timer? _shownTimer;
  // Cash fell short of the total: how the customer pays the rest - 'prompt' (an M-Pesa prompt to their phone) or 'till'
  // (they pay the shop's own till or paybill, and the cashier picks that payment).
  String _restBy = 'prompt';

  @override
  void initState() {
    super.initState();
    final cart = ref.read(cartProvider);
    _discountController.text = cart.appliedDiscount.cents == 0
        ? ''
        : cart.appliedDiscount.toMajorDouble.toStringAsFixed(2);
    _cashReceivedController.text = cart.cashReceived.cents == 0
        ? ''
        : cart.cashReceived.toMajorDouble.toStringAsFixed(2);
    _phoneController.text = cart.customerPhone;
    CartShortcuts.register(
      owner: this,
      switchPayment: _switchPaymentFromKeyboard,
      complete: _completeFromKeyboard,
      reopen: _reopenFromKeyboard,
    );
    // A split sale never completes by itself while the cash is still being typed (see the till panel's onAutoPay).
    _cashFocus.addListener(_cashFocusChanged);
  }

  void _cashFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CartShortcuts.unregister(this);
    _shownTimer?.cancel();
    _searchFocus.dispose();
    _cartScroll.dispose();
    for (final focus in _linePlusFocus.values) {
      focus.dispose();
    }
    _phoneFocus.dispose();
    _cashFocus.removeListener(_cashFocusChanged);
    _cashFocus.dispose();
    _tillCodeFocus.dispose();
    _tillCodeController.dispose();
    _discountController.dispose();
    _cashReceivedController.dispose();
    _phoneController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Chooses how the sale is paid and puts the cursor where the cashier types next: the customer's M-Pesa number for
  /// an M-Pesa prompt, the cash received for cash. (Nothing happens when that method is already the chosen one.)
  void _choosePayment(String method) {
    if (ref.read(cartProvider).paymentMethod == method) return;
    ref.read(cartProvider.notifier).setPaymentMethod(method);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // For Pochi/Buy Goods/Paybill the cashier usually taps the customer's payment in the list, so no keyboard is opened.
      if (method == 'mpesa_manual') return;
      (method == 'paystack' ? _phoneFocus : _cashFocus).requestFocus();
    });
  }

  /// Keys act on this cart only while it is the screen being looked at (not while a dialog or another page is on top).
  bool get _isOnTop => ModalRoute.of(context)?.isCurrent ?? false;

  /// F2 / F4 (new sale / cart) while this screen is already open: no second sale screen is opened over it. Looked at, the
  /// cursor goes to the search, ready for the next item; under a dialog or another page nothing happens (Esc gets back).
  void _reopenFromKeyboard() {
    if (!mounted || !_isOnTop || _submitting) return;
    _searchFocus.requestFocus();
  }

  /// F8: Cash -> M-Pesa -> Pochi/Buy Goods/Paybill -> Cash.
  void _switchPaymentFromKeyboard() {
    if (!mounted || !_isOnTop || _submitting) return;
    // The free trial takes cash only: there is nothing to switch to.
    if (ref.read(freeTrialLimitsProvider).value ?? false) return;
    final at = _paymentCycle.indexOf(ref.read(cartProvider).paymentMethod);
    _choosePayment(_paymentCycle[(at + 1) % _paymentCycle.length]);
  }

  /// F9 / Ctrl+Enter: exactly what the big button at the bottom does for the chosen method.
  void _completeFromKeyboard() {
    if (!mounted || !_isOnTop || _submitting) return;
    final state = ref.read(cartProvider);
    final userId = ref.read(sessionProvider)?.id;
    if (state.isEmpty || userId == null) return;
    if (_isCashShortfall(state)) {
      if (state.paymentMethod == 'cash' && _restBy == 'till') {
        _submitTill(
          ref.read(cartProvider.notifier),
          userId,
          cashReceived: state.cashReceived,
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The cash received is less than the total. Enter enough cash, or take the rest by an M-Pesa prompt '
            'to their phone or a payment to your Pochi/Buy Goods/Paybill.',
          ),
        ),
      );
      return;
    }
    _submit(ref.read(cartProvider.notifier), state.paymentMethod, userId);
  }

  /// A genuine, entered-but-insufficient cash amount - not simply "nothing typed in" (cents == 0), which is the
  /// existing "didn't bother recording it" case and completes as an ordinary cash sale.
  static bool _isCashShortfall(CartState state) {
    final total = state.appliedDiscount > state.subtotal
        ? const Money.zero()
        : state.subtotal - state.appliedDiscount;
    return state.paymentMethod == 'cash' &&
        state.cashReceived.cents > 0 &&
        state.cashReceived < total;
  }

  /// The items shown on the items side: every item on sale, or (something typed in the search) those whose name has it.
  List<Product> _matchesFor(List<Product> products, String query) {
    final needle = query.trim().toLowerCase();
    return products
        .where(
          (p) =>
              p.isActive &&
              (needle.isEmpty || p.name.toLowerCase().contains(needle)),
        )
        .toList();
  }

  /// Guards the one tap in this screen that discards something outright
  /// (every other control here just adjusts a quantity or a field) - a
  /// cashier's stray tap on the trash icon mid-sale used to drop the line
  /// with no way back except re-adding and re-entering its quantity.
  Future<void> _confirmRemove(CartNotifier cart, int index, String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove this item?'),
        content: Text('Remove "$name" from this sale?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) cart.removeAt(index);
  }

  /// A held sale opened from the list replaces the cart behind this screen's back, so the
  /// two text fields that were filled in once at start-up are brought in line with it. A
  /// value the cashier is typing already matches the cart, so their cursor is left alone.
  void _syncControllers(CartState next) {
    final typedDiscount = Money.fromMajor(
      double.tryParse(_discountController.text.trim()) ?? 0,
    );
    if (typedDiscount != next.appliedDiscount) {
      _discountController.text = next.appliedDiscount.cents == 0
          ? ''
          : next.appliedDiscount.toMajorDouble.toStringAsFixed(2);
    }
    final typedCash = Money.fromMajor(
      double.tryParse(_cashReceivedController.text.trim()) ?? 0,
    );
    if (typedCash != next.cashReceived) {
      _cashReceivedController.text = next.cashReceived.cents == 0
          ? ''
          : next.cashReceived.toMajorDouble.toStringAsFixed(2);
    }
    if (_phoneController.text != next.customerPhone) {
      _phoneController.text = next.customerPhone;
    }
  }

  /// Sets this sale aside (so the next customer can be served) and stays on this screen, cleared, with the cursor in the
  /// search to pick the next customer's items (2.1.2: the items are on this screen). The cashier can add a name or note to
  /// recognise it by.
  Future<void> _holdSale() async {
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) =>
          _HoldSaleDialog(initialName: ref.read(cartProvider).customerName),
    );
    if (chosen == null || !mounted) return;
    final user = ref.read(sessionProvider);
    final held = await ref
        .read(heldSalesProvider.notifier)
        .holdCurrent(label: chosen, heldBy: user?.name ?? 'Cashier');
    if (held == null || !mounted) return;
    _discountController.clear();
    _cashReceivedController.clear();
    _tillCodeController.clear();
    _searchController.clear();
    setState(() {
      _query = '';
      _restBy = 'prompt';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Sale held as "${held.label}". Find it under Held sales.',
        ),
      ),
    );
    _searchFocus.requestFocus();
  }

  Future<void> _addFromSearch(CartNotifier cart, Product product) async {
    if (!await addProductToCart(context, ref, product) || !mounted) return;
    _searchController.clear();
    setState(() => _query = '');
  }

  /// [product] is already in the cart: one more goes on its line (owner, 2026-12-19: "clicking it again will increase the
  /// quantity"), and the line is still brought into sight, marked for a moment, and given the cursor - on its + button,
  /// so Enter adds another.
  void _showInCart(Product product) {
    _searchController.clear();
    _shownTimer?.cancel();
    final items = ref.read(cartProvider).items;
    final index = items.indexWhere((item) => item.productId == product.id);
    if (index >= 0) {
      ref
          .read(cartProvider.notifier)
          .updateQuantity(index, items[index].quantity + 1);
    }
    setState(() {
      _query = '';
      _shownProductId = product.id;
    });
    _shownTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _shownProductId = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // the product's first line (with packs, a product can have more than one)
      String? lineId;
      for (final item in ref.read(cartProvider).items) {
        if (item.productId == product.id) {
          lineId = item.lineId;
          break;
        }
      }
      final line = lineId == null ? null : _lineKeys[lineId]?.currentContext;
      if (line == null || !mounted) return;
      await Scrollable.ensureVisible(
        line,
        duration: const Duration(milliseconds: 250),
        alignment: 0.3,
      );
      if (mounted) _linePlusFocus[lineId]?.requestFocus();
    });
  }

  /// The items side: the search box, made to stand out, at the top, and the shop's items under it - every item on sale,
  /// or those whose name has what is typed. Tapping an item puts it in the cart; tapping one already there adds one more
  /// to its line and shows that line.
  Widget _itemsPane(
    BuildContext context,
    CartNotifier cart,
    CartState cartState,
    AsyncValue<List<Product>> productsAsync,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    OutlineInputBorder border(double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: scheme.primary, width: width),
    );
    final inCart = <String, int>{};
    for (final item in cartState.items) {
      final id = item.productId;
      // single units, a pack counting as its units
      if (id != null) inCart[id] = (inCart[id] ?? 0) + item.units;
    }
    final asksForPack = chemistFeaturesOn(ref);
    final details = _LineDetails.of(context, ref);
    final products = productsAsync.value;
    final shown = _matchesFor(products ?? const [], _query);
    final Widget list;
    if (products == null) {
      list = productsAsync.hasError
          ? const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'The items could not be loaded. Close this screen and open it again.',
              ),
            )
          : const Center(child: CircularProgressIndicator());
    } else if (shown.isEmpty) {
      list = Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          _query.trim().isEmpty
              ? 'No items yet. Add them under Inventory, or add a manual item (the button next to the search).'
              : 'No products found.',
        ),
      );
    } else {
      list = ListView.builder(
        key: const Key('cart-search-results'),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        itemCount: shown.length,
        itemBuilder: (context, index) {
          final product = shown[index];
          return Card(
            margin: const EdgeInsets.only(bottom: 4),
            child: ListTile(
              key: Key('cart-search-result-${product.id}'),
              dense: true,
              title: Text(product.name),
              subtitle: details.line(
                context,
                product.priceFor(cartState.saleType).format(),
                product.id,
                product.categoryId,
                key: Key('cart-search-details-${product.id}'),
              ),
              trailing: _SearchPlace(
                product: product,
                inCart: inCart[product.id],
              ),
              // a medicine sold in packs always asks how it is sold this time (Chemist features)
              onTap: () =>
                  inCart.containsKey(product.id) &&
                      !(asksForPack && product.packs.isNotEmpty)
                  ? _showInCart(product)
                  : _addFromSearch(cart, product),
            ),
          );
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          key: const Key('cart-search-bar'),
          elevation: 3,
          // solid: the glass theme's page colour (the Scaffold itself is see-through since 2026-12-19)
          color: theme.canvasColor,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('cart-search'),
                    controller: _searchController,
                    focusNode: _searchFocus,
                    autofocus: true,
                    style: theme.textTheme.titleMedium,
                    decoration: InputDecoration(
                      hintText: 'Search by name, or scan a barcode...',
                      prefixIcon: Icon(Icons.search, color: scheme.primary),
                      filled: true,
                      fillColor: scheme.primaryContainer.withValues(
                        alpha: 0.35,
                      ),
                      border: border(2),
                      enabledBorder: border(2),
                      focusedBorder: border(3),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear the search',
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                                _searchFocus.requestFocus();
                              },
                            ),
                    ),
                    // Not digits-only (unlike a plain barcode field) -
                    // this doubles as a live name search, which needs
                    // letters. A real barcode scan still works the same
                    // way regardless: it types digits then Enter, handled
                    // below by onSubmitted's exact-match lookup.
                    textInputAction: TextInputAction.search,
                    onChanged: (value) => setState(() => _query = value),
                    onSubmitted: _handleSearchSubmitted,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.playlist_add),
                  tooltip: 'Add manual item',
                  onPressed: () => showAddManualItemDialog(context, ref),
                ),
              ],
            ),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }

  /// The top of the cart side: says it is the cart, and how many items are in it.
  Widget _cartHeader(BuildContext context, CartState cartState) {
    final theme = Theme.of(context);
    final count = cartState.itemCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          Icon(Icons.shopping_cart_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            count == 0
                ? 'Cart'
                : 'Cart · $count ${count == 1 ? 'item' : 'items'}',
            key: const Key('sale-cart-header'),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// Enter in the search: first an exact barcode match (what a keyboard-wedge scanner actually sends) goes in the cart;
  /// failing that, if typing has already turned up name matches in the items list, those are left showing rather than
  /// second-guessed with an error - only truly nothing (no barcode, no name matches either) gets its own message.
  Future<void> _handleSearchSubmitted(String value) async {
    final added = await handleBarcodeSearchSubmitted(context, ref, value);
    if (!mounted) return;
    if (added) {
      _searchController.clear();
      setState(() => _query = '');
      return;
    }
    final products = ref.read(allProductsProvider).value ?? const [];
    if (value.trim().isNotEmpty && _matchesFor(products, value).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No product found for "${value.trim()}".')),
      );
    }
  }

  /// The free trial takes cash only (owner, 2026-12-04; the shop's server refuses the rest anyway): says so instead of
  /// starting an M-Pesa prompt or a till payment. Reads what this screen already watches (the same answer that locks
  /// the payment chips and F8), so Complete Sale never waits on a storage read; a tap before it has loaded is refused
  /// by the shop's server in words instead.
  bool _refusedByFreeTrial() {
    final limited = ref.read(freeTrialLimitsProvider).value ?? false;
    if (limited) _showError(freeTrialCashOnlyMessage);
    return limited;
  }

  /// Chemist features: a cart with a prescription-only medicine (the shop has them on) needs its prescription before
  /// anything is charged. Null when the cashier cancelled the question (nothing is sold); otherwise the prescription,
  /// which is null for a cart that needs none.
  Future<({Prescription? prescription})?> _prescriptionForSale() async {
    if (_askingPrescription) return null;
    final items = ref.read(cartProvider).items;
    bool chemistOn;
    try {
      chemistOn = (await ref.read(chemistSettingsProvider.future)).enabled;
    } catch (_) {
      chemistOn = false;
    }
    // (checkout reads the switch again itself, and refuses a prescription-only medicine sold without one)
    if (!chemistOn || !mounted) return mounted ? (prescription: null) : null;
    final medicine = await ref
        .read(checkoutServiceProvider)
        .prescriptionOnlyIn(items);
    if (medicine == null) return (prescription: null);
    if (!mounted) return null;
    _askingPrescription = true;
    final Prescription? given;
    try {
      given = await showPrescriptionDialog(
        context,
        medicineName: medicine,
        initial: listEquals(_lastPrescriptionCart, items)
            ? _lastPrescription
            : null,
      );
    } finally {
      _askingPrescription = false;
    }
    if (given == null || !mounted) return null;
    _lastPrescription = given;
    _lastPrescriptionCart = items;
    return (prescription: given);
  }

  Future<void> _submit(
    CartNotifier cart,
    String paymentMethod,
    String userId, {
    // The customer pays by card (or any way the payment page offers) instead of approving an M-Pesa prompt.
    bool usePaymentPage = false,
  }) async {
    if (paymentMethod != 'cash' && _refusedByFreeTrial()) return;
    if (!mounted) return;
    if (paymentMethod == 'paystack' &&
        !usePaymentPage &&
        !looksLikeMpesaNumber(ref.read(cartProvider).customerPhone)) {
      _showError('Enter the customer\'s M-Pesa number, like 0712 345 678.');
      return;
    }
    if (paymentMethod == 'mpesa_manual') {
      await _submitTill(cart, userId);
      return;
    }
    final rx = await _prescriptionForSale();
    if (rx == null || !mounted) return;
    setState(() => _submitting = true);

    if (paymentMethod == 'paystack') {
      final service = ref.read(paystackPaymentServiceProvider);
      final state = ref.read(cartProvider);
      final result = await service.start(
        cart: state.items,
        discount: state.appliedDiscount,
        saleType: state.saleType,
        userId: userId,
        mpesaPhone: usePaymentPage ? '' : state.customerPhone,
        prescription: rx.prescription,
      );
      if (!mounted) return;
      setState(() => _submitting = false);
      result.when(
        ok: (session) {
          cart.clear();
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => PaystackWaitingScreen(session: session),
            ),
          );
        },
        failure: (message) => _showError(message),
      );
      return;
    }

    final service = ref.read(checkoutServiceProvider);
    final state = ref.read(cartProvider);
    final result = await service.checkout(
      cart: state.items,
      discount: state.appliedDiscount,
      saleType: state.saleType,
      paymentMethod: paymentMethod,
      referenceNote: '',
      userId: userId,
      cashReceived: paymentMethod == 'cash' && state.cashReceived.cents > 0
          ? state.cashReceived
          : null,
      prescription: rx.prescription,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    result.when(
      ok: (sale) {
        cart.clear();
        // Explicit, not just relying on dashboardChangeTicker to have
        // caught this write reactively - the dashboard may not have
        // been mounted/watching at all during checkout, and this
        // guarantees a fresh read the moment we land back on it
        // regardless of that.
        ref.invalidate(dashboardDataProvider);
        // go() alone would replace the whole stack with just the
        // receipt, leaving no way back to the dashboard - collapse to
        // the dashboard first, then push the receipt on top of it.
        context.go('/');
        context.push('/receipt/${sale.id}');
      },
      failure: (message) => _showError(message),
    );
  }

  /// Cash fell short of the total, so "Complete Sale" is disabled (see
  /// build()'s onPressed) - this sends an M-Pesa prompt for just the
  /// shortfall instead of the full total, so the cash already collected
  /// isn't charged again. On confirmation the sale completes as a
  /// single paid sale recording both the cash portion and this M-Pesa
  /// portion - see Sale.isSplitPayment/gatewayPortion.
  Future<void> _submitSplitPaystack(
    CartNotifier cart,
    String userId,
    Money cashReceived,
  ) async {
    if (_refusedByFreeTrial() || !mounted) return;
    if (!looksLikeMpesaNumber(ref.read(cartProvider).customerPhone)) {
      _showError('Enter the customer\'s M-Pesa number, like 0712 345 678.');
      return;
    }
    final rx = await _prescriptionForSale();
    if (rx == null || !mounted) return;
    setState(() => _submitting = true);
    final service = ref.read(paystackPaymentServiceProvider);
    final state = ref.read(cartProvider);
    final result = await service.start(
      cart: state.items,
      discount: state.appliedDiscount,
      saleType: state.saleType,
      userId: userId,
      cashReceived: cashReceived,
      mpesaPhone: state.customerPhone,
      prescription: rx.prescription,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    result.when(
      ok: (session) {
        cart.clear();
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PaystackWaitingScreen(session: session),
          ),
        );
      },
      failure: (message) => _showError(message),
    );
  }

  /// M-Pesa Till/Paybill: the shop's server is asked to use the customer's code on this sale, then the sale is saved. A
  /// payment bigger than the sale (or one whose amount could not be read) is asked about first.
  /// [cashReceived]: a split sale - the customer paid that much in cash and the till payment covers the rest.
  /// [prescription]: already asked for ([prescriptionAsked]; a payment asked about, tried again).
  Future<void> _submitTill(
    CartNotifier cart,
    String userId, {
    bool acceptAmount = false,
    Money? cashReceived,
    Prescription? prescription,
    bool prescriptionAsked = false,
  }) async {
    if (_refusedByFreeTrial() || !mounted) return;
    var rx = prescription;
    if (!prescriptionAsked) {
      final asked = await _prescriptionForSale();
      if (asked == null || !mounted) return;
      rx = asked.prescription;
    }
    setState(() => _submitting = true);
    final state = ref.read(cartProvider);
    final outcome = await ref
        .read(tillSaleServiceProvider)
        .complete(
          cart: state.items,
          discount: state.appliedDiscount,
          saleType: state.saleType,
          userId: userId,
          typedCode: _tillCodeController.text,
          acceptAmount: acceptAmount,
          cashReceived: cashReceived,
          knownAmounts: _tillPanelKey.currentState?.amounts ?? const {},
          prescription: rx,
        );
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (outcome) {
      case TillSaleDone():
        cart.clear();
        _tillCodeController.clear();
        _restBy = 'prompt';
        ref.invalidate(dashboardDataProvider);
        final messenger = ScaffoldMessenger.of(context);
        context.go('/');
        context.push('/receipt/${outcome.sale.id}');
        if (outcome.change.cents > 0) {
          messenger.showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 10),
              content: Text(
                'The customer paid ${outcome.paid!.format()}. Give back ${outcome.change.format()} in cash.',
              ),
            ),
          );
        }
      case TillSaleNeedsConfirmation():
        final paid = outcome.paid;
        final paidWords = outcome.payments > 1
            ? 'The customer\'s ${outcome.payments} payments add up to'
            : 'The customer paid';
        final goAhead = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              paid == null ? 'Amount not read' : 'The customer paid more',
            ),
            content: Text(
              paid == null
                  ? 'The amount in this M-Pesa message could not be read. Check the message on the shop phone. '
                        'Did the customer pay at least ${outcome.total.format()}${outcome.split ? ' (what the cash did not cover)' : ''}?'
                  : outcome.split
                  ? '$paidWords ${paid.format()} towards the ${outcome.total.format()} still owed. '
                        'Give back ${(paid - outcome.total).format()} in cash and complete the sale?'
                  : '$paidWords ${paid.format()} for a sale of ${outcome.total.format()}. '
                        'Give back ${(paid - outcome.total).format()} in cash and complete the sale?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Complete the sale'),
              ),
            ],
          ),
        );
        if (goAhead == true && mounted) {
          await _submitTill(
            cart,
            userId,
            acceptAmount: true,
            cashReceived: cashReceived,
            prescription: rx,
            prescriptionAsked: true,
          );
        }
      case TillSaleRefused():
        _showError(outcome.message);
        if (outcome.refreshList) _tillPanelKey.currentState?.reload();
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<CartState>(
      cartProvider,
      (previous, next) => _syncControllers(next),
    );
    final cartState = ref.watch(cartProvider);
    final cart = ref.read(cartProvider.notifier);
    final userId = ref.watch(sessionProvider)?.id;
    final heldCount = ref.watch(heldSalesProvider).length;
    final discount = cartState.appliedDiscount;
    final total = discount > cartState.subtotal
        ? const Money.zero()
        : cartState.subtotal - discount;
    final cashShortfall = _isCashShortfall(cartState);
    // The free trial takes cash only (owner, 2026-12-04): M-Pesa prompt and till are shown locked.
    final cashOnly = ref.watch(freeTrialLimitsProvider).value ?? false;
    // Settings > Payment Settings (2.1.16): with Paystack off the card payment page is not offered (the M-Pesa prompt goes
    // the way the shop chose - its server decides). Asked only once M-Pesa is chosen; unknown (offline): offered.
    final paymentPageOn =
        cartState.paymentMethod != 'paystack' ||
        (ref.watch(paymentOptionsProvider).value?.paystackEnabled ?? true);
    if (cashOnly && cartState.paymentMethod != 'cash') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(cartProvider).paymentMethod != 'cash') {
          ref.read(cartProvider.notifier).setPaymentMethod('cash');
        }
      });
    }
    final productsAsync = ref.watch(allProductsProvider);
    final wide = MediaQuery.sizeOf(context).width >= splitSaleScreenWidth;
    // each cart line's category, expiry and stock (owner, 2026-12-19)
    final details = _LineDetails.of(context, ref);
    final productById = {
      for (final p in productsAsync.value ?? const <Product>[]) p.id: p,
    };
    Widget lineDetails(int i) {
      final item = cartState.items[i];
      final product = item.productId == null
          ? null
          : productById[item.productId];
      return details.line(
        context,
        '${item.unitPrice.format()} each',
        item.productId,
        product?.categoryId,
        stockOf: product,
        key: Key('cart-line-details-${item.lineId}'),
      );
    }

    final cartList = ListView(
      controller: _cartScroll,
      // Every line is built, also out of sight, so a line picked in the search can be scrolled to (a list only builds
      // what is in sight, and a line that is not built cannot be found). A cart is never so long that this costs.
      scrollCacheExtent: const ScrollCacheExtent.pixels(1000000),
      padding: const EdgeInsets.all(16),
      children: [
        if (cartState.isEmpty) const Text('Your cart is empty.'),
        if (cartState.isEmpty && heldCount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => showHeldSalesSheet(context),
                icon: const Icon(Icons.pause_circle_outline),
                label: Text(
                  '$heldCount held ${heldCount == 1 ? 'sale is' : 'sales are'} waiting',
                ),
              ),
            ),
          ),
        for (var i = 0; i < cartState.items.length; i++)
          Card(
            key: cartState.items[i].productId == null
                ? null
                : _lineKeys.putIfAbsent(
                    cartState.items[i].lineId,
                    GlobalKey.new,
                  ),
            color:
                cartState.items[i].productId != null &&
                    cartState.items[i].productId == _shownProductId
                ? Theme.of(context).colorScheme.primaryContainer
                : null,
            shape:
                cartState.items[i].productId != null &&
                    cartState.items[i].productId == _shownProductId
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: Theme.of(context).colorScheme.primary,
                      width: 2,
                    ),
                  )
                : null,
            child: ListTile(
              title: Text(cartState.items[i].displayName),
              subtitle: cartState.items[i].hasWholesalePrice
                  ? Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        lineDetails(i),
                        _LinePriceType(
                          key: Key(
                            'cart-line-type-${cartState.items[i].lineId}',
                          ),
                          wholesale: cartState.items[i].wholesaleIn(
                            cartState.saleType,
                          ),
                          onPressed: () => cart.setLineWholesale(
                            i,
                            !cartState.items[i].wholesaleIn(cartState.saleType),
                          ),
                        ),
                      ],
                    )
                  : lineDetails(i),
              leading: IconButton(
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () =>
                    cart.updateQuantity(i, cartState.items[i].quantity - 1),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${cartState.items[i].quantity}'),
                  IconButton(
                    key: cartState.items[i].productId == null
                        ? null
                        : Key(
                            cartState.items[i].packName == null
                                ? 'cart-line-plus-${cartState.items[i].productId}'
                                : 'cart-line-plus-${cartState.items[i].productId}-${cartState.items[i].packName}',
                          ),
                    focusNode: cartState.items[i].productId == null
                        ? null
                        : _linePlusFocus.putIfAbsent(
                            cartState.items[i].lineId,
                            FocusNode.new,
                          ),
                    tooltip: 'One more',
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: () =>
                        cart.updateQuantity(i, cartState.items[i].quantity + 1),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove from sale',
                    onPressed: () =>
                        _confirmRemove(cart, i, cartState.items[i].displayName),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text('Sale type', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Retail'),
              selected: cartState.saleType == 'retail',
              onSelected: (_) => cart.setSaleType('retail'),
            ),
            ChoiceChip(
              label: const Text('Wholesale'),
              selected: cartState.saleType == 'wholesale',
              onSelected: (_) => cart.setSaleType('wholesale'),
            ),
          ],
        ),
        if (cartState.isMixed)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'This sale has lines at the retail price and lines at the wholesale price. '
              'Retail or Wholesale above puts every line at that price.',
              key: const Key('cart-mixed-note'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 16),
        Text('Payment method', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: _paymentMethodLabels.entries
              .map(
                (entry) => cashOnly && entry.key != 'cash'
                    ? Tooltip(
                        message: 'Locked during the free trial',
                        child: ChoiceChip(
                          key: Key('payment-locked-${entry.key}'),
                          avatar: const Icon(Icons.lock_outline, size: 16),
                          label: Text(entry.value),
                          selected: false,
                          onSelected: null,
                        ),
                      )
                    : Tooltip(
                        message:
                            'Switch the payment method (${CartShortcuts.switchPaymentHint})',
                        child: entry.key == 'paystack'
                            ? _MpesaChip(
                                label: entry.value,
                                selected: cartState.paymentMethod == entry.key,
                                onSelected: () => _choosePayment(entry.key),
                              )
                            : ChoiceChip(
                                label: Text(entry.value),
                                selected: cartState.paymentMethod == entry.key,
                                onSelected: (_) => _choosePayment(entry.key),
                              ),
                      ),
              )
              .toList(),
        ),
        if (cashOnly) ...[
          const SizedBox(height: 8),
          const FreeTrialLockNote(message: freeTrialCashOnlyMessage),
        ],
        if (cartState.paymentMethod == 'paystack' && !cashOnly) ...[
          const SizedBox(height: 16),
          TextField(
            key: const Key('mpesa-phone'),
            controller: _phoneController,
            focusNode: _phoneFocus,
            decoration: const InputDecoration(
              labelText: 'Customer\'s M-Pesa number',
              hintText: '0712 345 678',
              helperText: 'An M-Pesa prompt is sent to this phone. The customer enters their M-Pesa PIN and this screen updates by itself.',
              helperMaxLines: 3,
              prefixIcon: Icon(Icons.phone_android),
            ),
            keyboardType: TextInputType.phone,
            onChanged: cart.setCustomerPhone,
          ),
          if (paymentPageOn)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('use-payment-page'),
                onPressed: (_submitting || cartState.isEmpty || userId == null)
                    ? null
                    : () => _submit(
                        cart,
                        'paystack',
                        userId,
                        usePaymentPage: true,
                      ),
                child: const Text(
                  'Customer pays by card instead? Open the payment page',
                ),
              ),
            ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('cart-discount'),
                controller: _discountController,
                decoration: InputDecoration(
                  labelText: cartState.discountPercent > 0
                      ? 'Discount (${cartState.discountPercent}%)'
                      : 'Discount',
                ),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                // typing an amount is the manual discount (it ends a percent discount)
                onChanged: (value) => cart.setDiscount(
                  Money.fromMajor(double.tryParse(value.trim()) ?? 0),
                ),
              ),
            ),
            // Chemist features (owner, 2026-12-07): besides typing a discount, one tap gives 10% off - it follows the
            // cart as lines are added. Tapped again, the discount is back to typing one in.
            if (chemistFeaturesOn(ref) || cartState.discountPercent > 0) ...[
              const SizedBox(width: 12),
              FilterChip(
                key: const Key('cart-discount-10'),
                label: const Text('10% off'),
                selected: cartState.discountPercent == quickDiscountPercent,
                onSelected: (on) =>
                    cart.setDiscountPercent(on ? quickDiscountPercent : 0),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        _TotalsRow(label: 'Subtotal', value: cartState.subtotal),
        _TotalsRow(label: 'Discount', value: discount),
        _TotalsRow(label: 'Total', value: total, emphasize: true),
        if (cartState.paymentMethod == 'mpesa_manual' && !cashOnly) ...[
          const SizedBox(height: 16),
          TillPaymentsPanel(
            key: _tillPanelKey,
            codeController: _tillCodeController,
            codeFocus: _tillCodeFocus,
            total: total,
            // the one new payment of exactly the total completes the sale by itself (never while one is being completed)
            onAutoPay: (_submitting || cartState.isEmpty || userId == null)
                ? null
                : (payment) {
                    _tillCodeController.text = payment.code;
                    _submitTill(cart, userId);
                  },
          ),
        ],
        if (cartState.paymentMethod == 'cash') ...[
          const SizedBox(height: 16),
          TextField(
            controller: _cashReceivedController,
            focusNode: _cashFocus,
            decoration: const InputDecoration(
              labelText: 'Cash received (optional)',
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (value) => cart.setCashReceived(
              Money.fromMajor(double.tryParse(value.trim()) ?? 0),
            ),
          ),
          if (cartState.cashReceived.cents > 0) ...[
            const SizedBox(height: 4),
            _ChangeDueRow(cashReceived: cartState.cashReceived, total: total),
          ],
          if (cashShortfall && cashOnly) ...[
            const SizedBox(height: 12),
            Text(
              'During the free trial the whole sale is paid in cash: enter at least ${total.format()}.',
              key: const Key('free-trial-cash-short'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ],
          if (cashShortfall && !cashOnly) ...[
            const SizedBox(height: 12),
            Text(
              'How does the customer pay the rest (${(total - cartState.cashReceived).format()})?',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('rest-prompt'),
                  label: const Text('Prompt to their phone'),
                  selected: _restBy == 'prompt',
                  onSelected: _submitting
                      ? null
                      : (_) => setState(() => _restBy = 'prompt'),
                ),
                ChoiceChip(
                  key: const Key('rest-till'),
                  label: const Text('Paid to Pochi/Buy Goods/Paybill'),
                  selected: _restBy == 'till',
                  onSelected: _submitting
                      ? null
                      : (_) {
                          // the cash is typed: leave its box, so the rest can be matched to a payment
                          _cashFocus.unfocus();
                          setState(() => _restBy = 'till');
                        },
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_restBy == 'till')
              TillPaymentsPanel(
                key: _tillPanelKey,
                codeController: _tillCodeController,
                codeFocus: _tillCodeFocus,
                total: total - cartState.cashReceived,
                // the one new payment of exactly the rest completes the sale - never while the cash is still being typed
                onAutoPay:
                    (_submitting || userId == null || _cashFocus.hasFocus)
                    ? null
                    : (payment) {
                        _tillCodeController.text = payment.code;
                        _submitTill(
                          cart,
                          userId,
                          cashReceived: ref.read(cartProvider).cashReceived,
                        );
                      },
              )
            else ...[
              TextField(
                key: const Key('mpesa-phone-split'),
                controller: _phoneController,
                decoration: const InputDecoration(
                  labelText: 'Customer\'s M-Pesa number (for the rest)',
                  hintText: '0712 345 678',
                  prefixIcon: Icon(Icons.phone_android),
                ),
                keyboardType: TextInputType.phone,
                onChanged: cart.setCustomerPhone,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _submitting || userId == null
                    ? null
                    : () => _submitSplitPaystack(
                        cart,
                        userId,
                        cartState.cashReceived,
                      ),
                icon: const Icon(Icons.phone_android),
                label: Text(
                  'Send M-Pesa prompt for ${(total - cartState.cashReceived).format()}',
                ),
              ),
            ],
          ],
        ],
      ],
    );

    final checkoutBar = SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            OutlinedButton.icon(
              onPressed: (_submitting || cartState.isEmpty) ? null : _holdSale,
              icon: const Icon(Icons.pause_circle_outline),
              label: const Text('Hold'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Tooltip(
                message:
                    '${cartState.paymentMethod == 'paystack' ? 'Send the M-Pesa prompt' : 'Complete the sale'} (${CartShortcuts.completeHint})',
                child: FilledButton(
                  // M-Pesa is in Safaricom's green, here as on its choice above
                  style: cartState.paymentMethod == 'paystack'
                      ? FilledButton.styleFrom(
                          backgroundColor: safaricomGreenDeep,
                          foregroundColor: Colors.white,
                        )
                      : null,
                  onPressed:
                      (_submitting ||
                          cartState.isEmpty ||
                          userId == null ||
                          (cashShortfall && (_restBy != 'till' || cashOnly)))
                      ? null
                      : cashShortfall
                      ? () => _submitTill(
                          cart,
                          userId,
                          cashReceived: cartState.cashReceived,
                        )
                      : () => _submit(cart, cartState.paymentMethod, userId),
                  child: _submitting
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          cartState.paymentMethod == 'paystack'
                              ? 'Send M-Pesa prompt'
                              : 'Complete Sale',
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final itemsPane = KeyedSubtree(
      key: const Key('sale-items-pane'),
      child: _itemsPane(context, cart, cartState, productsAsync),
    );
    final cartPane = KeyedSubtree(
      key: const Key('sale-cart-pane'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cartHeader(context, cartState),
          const Divider(height: 1),
          Expanded(child: cartList),
          // side by side, the buttons are under the cart they complete; on a phone they are at the foot of the screen
          if (wide) ...[const Divider(height: 1), checkoutBar],
        ],
      ),
    );

    // Side by side, the buttons are at the foot of the cart, inside the screen (not the screen's own bottom bar, which a
    // message is always shown above): a message such as 'Added "Soda".' floats just above them instead of covering them.
    final theme = Theme.of(context);
    return Theme(
      data: wide
          ? theme.copyWith(
              snackBarTheme: theme.snackBarTheme.copyWith(
                behavior: SnackBarBehavior.floating,
                insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
              ),
            )
          : theme,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('New Sale'),
          actions: const [HeldSalesButton()],
        ),
        body: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: itemsPane),
                  const VerticalDivider(width: 1, thickness: 1),
                  Expanded(child: cartPane),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // more room for the items while the cart is empty, more for the cart once it has some
                  Expanded(flex: cartState.isEmpty ? 3 : 2, child: itemsPane),
                  const Divider(height: 1, thickness: 1),
                  Expanded(flex: cartState.isEmpty ? 2 : 3, child: cartPane),
                ],
              ),
        bottomNavigationBar: wide ? null : checkoutBar,
      ),
    );
  }
}

/// The M-Pesa payment choice, in Safaricom's green: outlined in green until chosen, then filled green with white writing.
class _MpesaChip extends StatelessWidget {
  const _MpesaChip({
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    // green writing on the screen's own background: the darker green on a light one, Safaricom's own on a dark one
    final ink = Theme.of(context).brightness == Brightness.dark
        ? safaricomGreen
        : safaricomGreenDeep;
    return ChoiceChip(
      key: const Key('payment-mpesa'),
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      selectedColor: safaricomGreenDeep,
      checkmarkColor: Colors.white,
      side: BorderSide(
        color: selected ? safaricomGreenDeep : safaricomGreen,
        width: 1.5,
      ),
      labelStyle: TextStyle(
        color: selected ? Colors.white : ink,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

/// Live calculator, shown for any entered cash amount. A shortfall
/// ("Still owed") does gate "Complete Sale" (see build()'s onPressed) -
/// the cashier resolves it either by entering more cash or by sending
/// an M-Pesa prompt for the remainder, both surfaced right below this.
/// A cart line's own price: Retail or Wholesale - tap to switch just this line (1.0.101: a sale can mix them).
class _LinePriceType extends StatelessWidget {
  const _LinePriceType({
    super.key,
    required this.wholesale,
    required this.onPressed,
  });

  final bool wholesale;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: wholesale
          ? 'Sell this line at the retail price'
          : 'Sell this line at the wholesale price',
      child: ActionChip(
        avatar: const Icon(Icons.swap_horiz, size: 16),
        label: Text(wholesale ? 'Wholesale' : 'Retail'),
        backgroundColor: wholesale ? scheme.secondaryContainer : null,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onPressed: onPressed,
      ),
    );
  }
}

class _ChangeDueRow extends StatelessWidget {
  final Money cashReceived;
  final Money total;

  const _ChangeDueRow({required this.cashReceived, required this.total});

  @override
  Widget build(BuildContext context) {
    final change = cashReceived - total;
    final short = change.isNegative;
    final style = Theme.of(context).textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.bold,
      color: short ? Theme.of(context).colorScheme.error : null,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(short ? 'Still owed' : 'Change due', style: style),
        Text((short ? Money(-change.cents) : change).format(), style: style),
      ],
    );
  }
}

/// The small label on an item in the items list: the product is already in the cart (how many), or how many are in
/// stock.
/// Where a search result stands: "In cart × N" when it is in the cart, and always its stock - green above the reorder
/// level, red at or below it (owner, 2026-12-19: "when a product is already in cart I can no longer see its stock").
class _SearchPlace extends StatelessWidget {
  const _SearchPlace({required this.product, required this.inCart});
  final Product product;
  final int? inCart;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = Theme.of(context).textTheme.labelSmall;
    final stock = product.stockQty;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (inCart != null)
          Container(
            key: Key('cart-search-in-cart-${product.id}'),
            margin: const EdgeInsets.only(right: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              'In cart × $inCart',
              style: label?.copyWith(
                color: scheme.onPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        Container(
          key: Key('cart-search-in-inventory-${product.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: stockLevelColor(context, product).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            stock > 0 ? '$stock in stock' : 'None in stock',
            style: label?.copyWith(
              color: stockLevelColor(context, product),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

/// The small print under an item's name on New Sale - in the list and on a cart line: its price, its category and
/// (Chemist features) the batch that sells next with its expiry and batch number (owner, 2026-12-19).
class _LineDetails {
  _LineDetails._(this.categoryNames, this.expiries, this.today, this.soonLimit);

  factory _LineDetails.of(BuildContext context, WidgetRef ref) {
    final categories =
        ref.watch(productFormCategoriesProvider).value ?? const <Category>[];
    final expiries = chemistFeaturesOn(ref)
        ? (ref.watch(shelfExpiryProvider).value ??
              const <String, ShelfExpiry>{})
        : const <String, ShelfExpiry>{};
    return _LineDetails._(
      {for (final c in categories) c.id: c.name},
      expiries,
      shelfToday(ref),
      shelfSoonLimit(ref),
    );
  }

  final Map<String, String> categoryNames;
  final Map<String, ShelfExpiry> expiries;
  final String today;

  /// 2.1.16: the last day of the warning window, so a medicine that expires soon shows "Expires soon" in amber.
  final String? soonLimit;

  /// [stockOf]: also the product's stock, green above its reorder level and red at or below it (on a cart line).
  Widget line(
    BuildContext context,
    String price,
    String? productId,
    String? categoryId, {
    Product? stockOf,
    Key? key,
  }) {
    final category = categoryId == null ? null : categoryNames[categoryId];
    final expiry = productId == null ? null : expiries[productId];
    return Text.rich(
      TextSpan(
        text: price,
        children: [
          if (category != null) TextSpan(text: ' · $category'),
          if (expiry != null) ...[
            const TextSpan(text: ' · '),
            TextSpan(
              text: expiry.label(today: today, soonLimit: soonLimit),
              style: shelfExpiryStyle(
                context,
                expiry,
                today,
                soonLimit: soonLimit,
              ),
            ),
          ],
          if (stockOf != null) ...[
            const TextSpan(text: ' · '),
            TextSpan(
              text: stockOf.stockQty > 0
                  ? '${stockOf.stockQty} in stock'
                  : 'None in stock',
              style: TextStyle(
                color: stockLevelColor(context, stockOf),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
      key: key,
    );
  }
}

class _TotalsRow extends StatelessWidget {
  final String label;
  final Money value;
  final bool emphasize;

  const _TotalsRow({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = emphasize
        ? Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.bold)
        : Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: style),
          Text(value.format(), style: style),
        ],
      ),
    );
  }
}

/// The dialog owns its text controller, so the controller outlives the dialog's closing animation.
class _HoldSaleDialog extends StatefulWidget {
  final String initialName;
  const _HoldSaleDialog({required this.initialName});

  @override
  State<_HoldSaleDialog> createState() => _HoldSaleDialogState();
}

class _HoldSaleDialogState extends State<_HoldSaleDialog> {
  late final _label = TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Hold this sale'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'It is set aside so you can serve someone else. Open it again from Held sales to finish or throw it away. Stock is not taken until it is completed.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _label,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Name or note (optional)',
              hintText: 'e.g. Mama Njeri',
            ),
            onSubmitted: (value) => Navigator.pop(context, value),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _label.text),
          child: const Text('Hold sale'),
        ),
      ],
    );
  }
}

import 'package:freezed_annotation/freezed_annotation.dart';
import '../../core/utils/money.dart';
import '../../domain/entities/cart_item.dart';

part 'cart_state.freezed.dart';

/// UI-workflow state for an in-progress sale - not a domain concept
/// reused elsewhere, so unlike CartItem this lives in features/, not
/// domain/entities/. CheckoutService only ever sees the plain
/// `List<CartItem>` this produces at checkout time.
@freezed
abstract class CartState with _$CartState {
  const factory CartState({
    @Default([]) List<CartItem> items,
    @Default('retail') String saleType,
    @Default(Money.zero()) Money discount,
    @Default('') String customerName,
    @Default('') String customerPhone,
    @Default('cash') String paymentMethod,
    @Default('') String referenceNote,
    // Cash only - what the cashier enters as the amount tendered, purely
    // to display change due. Zero means "not entered", not a real 0
    // tendered (see CartScreen: the change row only shows once this is
    // above zero).
    @Default(Money.zero()) Money cashReceived,
    // Chemist features (2.1.5): a discount of this percent of the subtotal (the "10% off" button) instead of the amount
    // in [discount] - it follows the cart as lines are added or taken away. 0 = the amount typed in.
    @Default(0) int discountPercent,
  }) = _CartState;

  const CartState._();

  Money get subtotal => items.fold(const Money.zero(), (sum, item) => sum + item.lineTotal);

  /// The discount the sale gets: [discountPercent] of the subtotal (to the cent), or the amount typed in.
  Money get appliedDiscount {
    if (discountPercent <= 0) return discount;
    final cents = subtotal.cents;
    return cents <= 0 ? const Money.zero() : Money((cents * discountPercent + 50) ~/ 100);
  }

  bool get isEmpty => items.isEmpty;

  bool get isNotEmpty => !isEmpty;

  int get itemCount => items.fold(0, (sum, item) => sum + item.quantity);

  /// Whether some catalog lines are at the retail price and some at the wholesale price (each line can be switched on
  /// its own; the Retail/Wholesale choice sets them all).
  bool get isMixed {
    var retail = false;
    var wholesale = false;
    for (final item in items) {
      if (item.isManual) continue;
      if (item.wholesaleIn(saleType)) {
        wholesale = true;
      } else {
        retail = true;
      }
    }
    return retail && wholesale;
  }
}

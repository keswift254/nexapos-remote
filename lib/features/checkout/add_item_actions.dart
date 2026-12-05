import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../data/repositories/product_repository_impl.dart' show productRepositoryProvider;
import '../../domain/entities/product.dart';
import '../../domain/services/chemist_settings.dart';
import 'cart_notifier.dart';

/// Puts [product] in the cart. A medicine sold in packs (Chemist features on) first asks how it is sold this time -
/// by the single unit or by one of its packs, each at its own price. Returns whether it went in (false when that
/// question was closed without an answer). A product without packs goes in at once, before anything is awaited.
Future<bool> addProductToCart(BuildContext context, WidgetRef ref, Product product) async {
  final cart = ref.read(cartProvider.notifier);
  if (product.packs.isEmpty) {
    cart.addProduct(product);
    return true;
  }
  bool chemistOn;
  try {
    chemistOn = (await ref.read(chemistSettingsProvider.future)).enabled;
  } catch (_) {
    chemistOn = false;
  }
  if (!context.mounted) return false;
  if (!chemistOn) {
    cart.addProduct(product);
    return true;
  }
  final saleType = ref.read(cartProvider).saleType;
  final choice = await showDialog<({ProductPack? pack})>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('Sell ${product.name} by'),
      children: [
        SimpleDialogOption(
          key: const Key('pack-choice-single'),
          onPressed: () => Navigator.of(context).pop((pack: null)),
          child: _PackOption(
            label: 'Single unit',
            price: product.priceFor(saleType).format(),
            detail: '${product.stockQty} in stock',
          ),
        ),
        for (final pack in product.packs)
          SimpleDialogOption(
            key: Key('pack-choice-${pack.name}'),
            onPressed: () => Navigator.of(context).pop((pack: pack)),
            child: _PackOption(
              label: pack.label,
              price: pack.priceFor(saleType).format(),
              detail: product.stockQty >= pack.units
                  ? '${product.stockQty ~/ pack.units} in stock'
                  : 'not enough in stock',
            ),
          ),
      ],
    ),
  );
  if (choice == null || !context.mounted) return false;
  cart.addProduct(product, pack: choice.pack);
  return true;
}

class _PackOption extends StatelessWidget {
  const _PackOption({required this.label, required this.price, required this.detail});

  final String label;
  final String price;
  final String detail;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: Theme.of(context).textTheme.titleSmall),
                  Text(detail, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Text(price),
          ],
        ),
      );
}

/// Shared between NewSaleScreen (the product browser) and CartScreen
/// (which offers the same shortcut so a cashier doesn't have to leave
/// checkout to add one more item) - kept in one place so the dialog and
/// its validation can't drift between the two call sites.
Future<void> showAddManualItemDialog(BuildContext context, WidgetRef ref) async {
  final nameController = TextEditingController();
  final qtyController = TextEditingController(text: '1');
  final priceController = TextEditingController();
  final saved = await showDialog<bool>(
    context: context,
    builder: (context) {
      void submit() => Navigator.pop(context, true);
      return AlertDialog(
        title: const Text('Add manual item'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(labelText: 'Item name'),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => submit(),
            ),
            TextField(
              controller: qtyController,
              decoration: const InputDecoration(labelText: 'Quantity'),
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => submit(),
            ),
            TextField(
              controller: priceController,
              decoration: const InputDecoration(labelText: 'Price'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => submit(),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Add')),
        ],
      );
    },
  );
  if (saved != true) return;

  final name = nameController.text.trim();
  final quantity = int.tryParse(qtyController.text.trim()) ?? 0;
  final price = double.tryParse(priceController.text.trim());
  if (name.isEmpty || quantity < 1 || price == null || price <= 0) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a name, quantity of at least 1, and a price above 0.')),
      );
    }
    return;
  }
  ref.read(cartProvider.notifier).addManualItem(
        name: name,
        quantity: quantity,
        price: Money.fromMajor(price),
      );
}

/// Looks [code] up as a barcode and adds it straight to the cart if it
/// matches an active product (a medicine sold in packs asks how first,
/// see [addProductToCart]). Returns true when it matched (so the caller
/// knows to clear its own search field/controller) - false leaves the
/// text as an ordinary, still-uncommitted search query for the caller
/// to keep handling itself (NewSaleScreen filters its product grid by
/// it; CartScreen has no such grid, so it just leaves the text alone).
Future<bool> handleBarcodeSearchSubmitted(BuildContext context, WidgetRef ref, String code) async {
  final trimmed = code.trim();
  if (trimmed.isEmpty) return false;
  final product = await ref.read(productRepositoryProvider).findByBarcode(trimmed);
  if (!context.mounted) return false;
  if (product == null || !product.isActive) return false;
  if (!await addProductToCart(context, ref, product) || !context.mounted) return true;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('Added "${product.name}" from barcode scan.'), duration: const Duration(seconds: 1)),
  );
  return true;
}

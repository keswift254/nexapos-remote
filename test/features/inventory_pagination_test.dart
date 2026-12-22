import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';

class _Session extends SessionNotifier {
  @override
  User? build() => null;
}

void main() {
  testWidgets('desktop inventory card keeps actions beside product details', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_Session.new),
          productFormCategoriesProvider.overrideWith((ref) async => []),
          allProductsProvider.overrideWith(
            (ref) async => [
              Product(
                id: 'wide-product',
                sku: 'wide-product',
                name: 'Fullscap',
                categoryId: '',
                retailPrice: const Money(250),
                wholesalePrice: const Money(250),
                costPrice: const Money(100),
                stockQty: 20,
                reorderLevel: 1,
                status: 'active',
              ),
            ],
          ),
        ],
        child: const MaterialApp(home: ProductsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Fullscap'),
      matching: find.byType(Card),
    );
    expect(card, findsOneWidget);
    expect(tester.getSize(card).height, lessThan(130));
    expect(find.text('Adjust stock'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'next page stays tappable above Add Product on small Android screens',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      tester.view.padding = const FakeViewPadding(bottom: 32);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWith(_Session.new),
            productFormCategoriesProvider.overrideWith((ref) async => []),
            allProductsProvider.overrideWith(
              (ref) async => List.generate(
                11,
                (i) => Product(
                  id: '$i',
                  sku: '$i',
                  name: 'Product $i',
                  categoryId: '',
                  retailPrice: const Money(100),
                  wholesalePrice: const Money(100),
                  costPrice: const Money(50),
                  stockQty: 5,
                  reorderLevel: 1,
                  status: 'active',
                ),
              ),
            ),
          ],
          child: const MaterialApp(home: ProductsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Adjust stock'), findsWidgets);
      final firstProduct = find.ancestor(
        of: find.text('Product 0'),
        matching: find.byType(Card),
      );
      expect(firstProduct, findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find
                  .descendant(of: firstProduct, matching: find.byType(InkWell))
                  .first,
            )
            .onTap,
        isNotNull,
      );
      await tester.tap(
        find.descendant(
          of: firstProduct,
          matching: find.byTooltip('More product actions'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.tune), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      final next = find.byTooltip('Next page');
      final add = find.widgetWithText(FilledButton, 'Add Product');
      expect(tester.getRect(next).overlaps(tester.getRect(add)), isFalse);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text('Page 2 of 2'), findsOneWidget);
      expect(find.text('Product 10'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

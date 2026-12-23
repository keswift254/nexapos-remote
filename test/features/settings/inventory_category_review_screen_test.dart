import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/services/shop_sections.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart'
    show allProductsProvider, productFormCategoriesProvider;
import 'package:nexapos_mobile/features/settings/inventory_category_review_screen.dart';

void main() {
  testWidgets(
    'review lists a strong match and waits for the owner to select it',
    (tester) async {
    tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            shopSectionsOnProvider.overrideWith((ref) => Stream.value(true)),
            allProductsProvider.overrideWith(
              (ref) async => const [
                Product(
                  id: 'p1',
                  sku: 'P1',
                  name: 'Paracetamol 500mg',
                  categoryId: 'general',
                  retailPrice: Money(100),
                  wholesalePrice: Money.zero(),
                  costPrice: Money.zero(),
                  stockQty: 2,
                  reorderLevel: 0,
                  status: 'active',
                ),
              ],
            ),
            productFormCategoriesProvider.overrideWith(
              (ref) async => const [
                Category(
                  id: 'general',
                  name: 'General goods',
                  status: 'active',
                  section: 'general',
                ),
                Category(
                  id: 'pain',
                  name: 'Painkillers',
                  status: 'active',
                  section: 'pharmacy',
                ),
              ],
            ),
          ],
          child: const MaterialApp(home: InventoryCategoryReviewScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('1 suggested'), findsOneWidget);
      expect(find.text('Apply 0 selected changes'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Apply 0 selected changes'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Select confident suggestions'));
      await tester.pumpAndSettle();
      expect(find.text('Apply 1 selected changes'), findsOneWidget);
    },
  );
}

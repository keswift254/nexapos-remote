import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/services/inventory_category_matcher.dart';
import 'package:nexapos_mobile/domain/services/stock_purchase_date.dart';

const categories = [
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
  Category(
    id: 'anti',
    name: 'Antibiotics',
    status: 'active',
    section: 'pharmacy',
  ),
  Category(
    id: 'hair',
    name: 'Hair Care',
    status: 'active',
    section: 'cosmetics',
  ),
  Category(
    id: 'scent',
    name: 'Fragrances',
    status: 'active',
    section: 'cosmetics',
  ),
];

Product product(String id, String name, {String category = 'general'}) =>
    Product(
      id: id,
      sku: id,
      name: name,
      categoryId: category,
      retailPrice: const Money(100),
      wholesalePrice: const Money.zero(),
      costPrice: const Money.zero(),
      stockQty: 1,
      reorderLevel: 0,
      status: 'active',
    );

void main() {
  test('specific medicine names and shop category phrases produce reviewable suggestions', () {
    final matches = const InventoryCategoryMatcher().review([
      product('p1', 'Paracetamol 500mg tablets'),
      product('p2', 'Amoxicillin capsules'),
      product('p3', 'Hair Care Shampoo'),
      product('p4', 'Ibuprofen 200mg', category: 'pain'),
    ], categories);
    expect(matches.map((match) => match.suggestedCategory?.id), [
      'pain',
      'anti',
      'hair',
      'pain',
    ]);
    expect(matches.map((match) => match.status), [
      CategoryMatchStatus.suggested,
      CategoryMatchStatus.suggested,
      CategoryMatchStatus.suggested,
      CategoryMatchStatus.alreadyMatched,
    ]);
  });

  test(
    'conflicting, unknown and disabled category names remain manual work',
    () {
      final matches = const InventoryCategoryMatcher().review(
        [
          product('p1', 'Shampoo perfume gift set'),
          product('p2', 'Acme X100 special'),
        ],
        [
          ...categories,
          const Category(id: 'inactive', name: 'Gift Sets', status: 'disabled'),
        ],
      );
      expect(
        matches.every(
          (match) => match.status == CategoryMatchStatus.needsReview,
        ),
        isTrue,
      );
      expect(matches[0].reason, contains('Several categories'));
      expect(matches[1].suggestedCategory, isNull);
    },
  );

  test('a medicine category in the wrong shop section is flagged before reassignment', () {
    final wrongSections = [
      ...categories.where((category) => category.id != 'pain'),
      const Category(
        id: 'pain',
        name: 'Painkillers',
        status: 'active',
        section: 'general',
      ),
    ];
    final match = const InventoryCategoryMatcher().review([
      product('p1', 'Paracetamol 500mg'),
    ], wrongSections).single;
    expect(match.status, CategoryMatchStatus.needsReview);
    expect(match.reason, contains('put it in Pharmacy'));
  });

  test('a recognized product reports a missing shop category', () {
    final match = const InventoryCategoryMatcher().review([
      product('p1', 'Amoxicillin capsules'),
    ], categories.where((category) => category.id != 'anti').toList()).single;
    expect(match.status, CategoryMatchStatus.needsReview);
    expect(match.reason, contains('shop has no such category'));
  });

  test(
    'verified Kenyan brand names and full ingredient names suggest a category',
    () {
      final matches = const InventoryCategoryMatcher().review(
        [
          product('p1', 'Panadol ActiFast 500mg'),
          product('p2', 'Cofanart 20/120 tablets'),
          product('p3', 'Artefan suspension'),
          product('p4', 'Cefixime 200mg capsules'),
        ],
        [
          ...categories,
          const Category(
            id: 'malaria',
            name: 'Antimalarials',
            status: 'active',
            section: 'pharmacy',
          ),
        ],
      );
      expect(matches.map((match) => match.suggestedCategory?.name), [
        'Painkillers',
        'Antimalarials',
        'Antimalarials',
        'Antibiotics',
      ]);
      expect(
        matches.every((match) => match.status == CategoryMatchStatus.suggested),
        isTrue,
      );
    },
  );

  test(
    'short drug names remain for manual review even with a matching category',
    () {
      final matches = const InventoryCategoryMatcher().review([
        product('p1', 'PCM tabs 500'),
        product('p2', 'AMOX caps'),
        product('p3', 'MTX tabs'),
      ], categories);
      expect(matches.map((match) => match.status), [
        CategoryMatchStatus.needsReview,
        CategoryMatchStatus.needsReview,
        CategoryMatchStatus.needsReview,
      ]);
      expect(matches[0].reason, contains('Confirm the full product name'));
      expect(matches[1].reason, contains('Confirm the full product name'));
      expect(matches[2].suggestedCategory, isNull);
    },
  );

  test('real inventory spelling variants help without treating current labels as truth', () {
    final shopCategories = [
      ...categories,
      const Category(
        id: 'worms',
        name: 'Alhelminhics',
        status: 'active',
        section: 'pharmacy',
      ),
      const Category(
        id: 'viral',
        name: 'Antiviral',
        status: 'active',
        section: 'pharmacy',
      ),
      const Category(
        id: 'pain-alt',
        name: 'Pain Killer',
        status: 'active',
        section: 'pharmacy',
      ),
    ];
    final matches = const InventoryCategoryMatcher().review([
      product('p1', 'Albendazole 400mg tablets', category: 'general'),
      product('p2', 'Aciclovir cream 5%', category: 'general'),
      product('p3', 'ABZ 400mg', category: 'anti'),
      product('p4', 'Aceclofenac 100mg tablets', category: 'general'),
    ], shopCategories);
    expect(matches[0].suggestedCategory?.id, 'worms');
    expect(matches[0].status, CategoryMatchStatus.suggested);
    expect(matches[1].suggestedCategory?.id, 'viral');
    expect(matches[1].status, CategoryMatchStatus.suggested);
    expect(matches[2].status, CategoryMatchStatus.needsReview);
    expect(matches[2].reason, contains('Confirm the full product name'));
    expect(matches[3].status, CategoryMatchStatus.needsReview);
  });

  test(
    'purchase date survives in a movement note without changing its audit time',
    () {
      final note = stockPurchaseNote(DateTime(2026, 12, 5), 'Supplier A');
      expect(note, 'Purchase date: 2026-12-05\nSupplier A');
      expect(stockPurchaseDateFromNote(note), '2026-12-05');
      expect(stockPurchaseDateFromNote('Purchase date: 2026-02-30'), isNull);
      expect(stockPurchaseDateFromNote('ordinary adjustment'), isNull);
    },
  );
}

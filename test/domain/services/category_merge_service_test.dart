import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Category, Product;
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/category_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/services/category_duplicates.dart';
import 'package:nexapos_mobile/domain/services/category_merge_service.dart';
import 'package:nexapos_mobile/domain/services/category_service.dart';

void main() {
  late AppDatabase db;
  late SyncMetadataService sync;
  late CategoryRepositoryImpl categories;
  late ProductRepositoryImpl products;
  final ids = UuidIdGenerator();
  const clock = SystemClock();

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    sync = SyncMetadataService(db);
    categories = CategoryRepositoryImpl(db, db.categoriesDao, sync, clock, ids);
    products = ProductRepositoryImpl(db, db.productsDao, sync, clock, ids);
  });
  tearDown(() async => db.close());

  Future<void> addProduct(String id, String name, String categoryId) => products
      .create(
        Product(
          id: id,
          sku: id,
          name: name,
          categoryId: categoryId,
          retailPrice: const Money(100),
          wholesalePrice: const Money.zero(),
          costPrice: const Money.zero(),
          stockQty: 0,
          reorderLevel: 0,
          status: 'active',
        ),
      )
      .then((_) {});

  test(
    'new equivalent names are blocked and existing duplicates are highlighted',
    () async {
      await categories.create(
        const Category(id: 'keep', name: 'Painkillers', status: 'active'),
      );
      final result = await CategoryService(
        categories,
        ids,
      ).create(' pain killer ');
      expect(result.isFailure, isTrue);
      await categories.create(
        const Category(id: 'old', name: 'Pain Killer', status: 'active'),
      );
      expect(
        duplicateCategories(await categories.getAll()).values.single.length,
        2,
      );
    },
  );

  test('merge moves all products and tombstones only the duplicate', () async {
    await categories.create(
      const Category(id: 'keep', name: 'Painkillers', status: 'active'),
    );
    await categories.create(
      const Category(id: 'old', name: 'Pain Killer', status: 'active'),
    );
    await addProduct('p1', 'Ibuprofen 200mg', 'old');
    await addProduct('p2', 'Paracetamol 500mg', 'old');
    final result = await CategoryMergeService(
      db,
      sync,
      clock,
    ).merge('old', 'keep');
    expect(result.isOk, isTrue);
    expect(
      (await products.getAll()).every(
        (product) => product.categoryId == 'keep',
      ),
      isTrue,
    );
    expect(await categories.findById('old'), isNull);
    expect(await categories.findById('keep'), isNotNull);
  });

  test('a product name conflict stops the whole merge', () async {
    await categories.create(
      const Category(id: 'keep', name: 'Painkillers', status: 'active'),
    );
    await categories.create(
      const Category(id: 'old', name: 'Pain Killer', status: 'active'),
    );
    await addProduct('p1', 'Ibuprofen 200mg', 'old');
    await addProduct('p2', 'Ibuprofen 200mg', 'keep');
    final result = await CategoryMergeService(
      db,
      sync,
      clock,
    ).merge('old', 'keep');
    expect(result.isFailure, isTrue);
    expect((await products.findById('p1'))?.categoryId, 'old');
    expect(await categories.findById('old'), isNotNull);
  });
}

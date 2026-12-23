import 'package:drift/drift.dart';

import '../../core/result.dart';
import '../../core/utils/clock.dart';
import '../../data/local/database.dart';
import '../../data/local/sync_metadata.dart';
import 'category_duplicates.dart';

class CategoryMergeService {
  const CategoryMergeService(this.db, this.sync, this.clock);

  final AppDatabase db;
  final SyncMetadataService sync;
  final Clock clock;

  /// Moves every non-deleted product, then tombstones the duplicate in one
  /// local transaction. Name conflicts stop the whole merge before any write.
  Future<Result<int>> merge(String duplicateId, String keepId) async {
    if (duplicateId == keepId) {
      return const Result.failure('Choose another category to keep.');
    }
    try {
      final count = await db.transaction(() async {
        final duplicate = await db.categoriesDao.findById(duplicateId);
        final keep = await db.categoriesDao.findById(keepId);
        if (duplicate == null ||
            keep == null ||
            keep.status != 'active' ||
            categoryDuplicateKey(duplicate.name) !=
                categoryDuplicateKey(keep.name)) {
          throw StateError(
            'Choose two matching categories and an active category to keep.',
          );
        }
        final products = await db.productsDao.getAll();
        final moving = products
            .where((product) => product.categoryId == duplicateId)
            .toList();
        final namesInTarget = products
            .where((product) => product.categoryId == keepId)
            .map((product) => product.name.trim().toLowerCase())
            .toSet();
        for (final product in moving) {
          if (namesInTarget.contains(product.name.trim().toLowerCase())) {
            throw StateError(
              'Both categories contain “${product.name}”. Resolve that product before merging.',
            );
          }
        }
        final now = clock.now().toIso8601String();
        for (final product in moving) {
          await db.productsDao.updateProduct(
            product.id,
            ProductsCompanion(
              categoryId: Value(keepId),
              updatedAt: Value(now),
              localRev: Value(await sync.nextLocalRev()),
            ),
          );
        }
        await db.categoriesDao.updateCategory(
          duplicateId,
          CategoriesCompanion(
            deletedAt: Value(now),
            updatedAt: Value(now),
            status: const Value('disabled'),
            localRev: Value(await sync.nextLocalRev()),
          ),
        );
        return moving.length;
      });
      return Result.ok(count);
    } catch (error) {
      return Result.failure(
        error is StateError
            ? error.message
            : 'Could not merge categories: $error',
      );
    }
  }
}

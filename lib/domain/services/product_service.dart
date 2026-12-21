import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/id_generator.dart';
import '../../core/utils/money.dart';
import '../../data/repositories/product_repository_impl.dart';
import '../entities/product.dart';
import '../repositories/product_repository.dart';
import 'sku_generator.dart';
import 'stock_service.dart';

part 'product_service.g.dart';

@Riverpod(keepAlive: true)
ProductService productService(Ref ref) {
  return ProductService(
    ref.watch(productRepositoryProvider),
    ref.watch(stockServiceProvider),
    ref.watch(idGeneratorProvider),
  );
}

/// The most pack sizes one product can have (Chemist features).
const maxPacksPerProduct = 6;

/// What is wrong with [packs] for a product (Chemist features), or null when they can be saved: each needs a name, a
/// number of single units (2 or more) and a retail price; no two may share a name.
String? packsProblem(List<ProductPack> packs) {
  if (packs.length > maxPacksPerProduct) return 'A product can have at most $maxPacksPerProduct packs.';
  final names = <String>{};
  for (final pack in packs) {
    final name = pack.name.trim();
    if (name.isEmpty) return 'Give each pack a name, like Strip or Box.';
    if (name.length > ProductPack.maxNameLength) {
      return 'A pack name can be at most ${ProductPack.maxNameLength} characters.';
    }
    if (!names.add(name.toLowerCase())) return 'Two packs are called "$name". Give each its own name.';
    if (pack.units < 2 || pack.units > ProductPack.maxUnits) {
      return 'A pack holds between 2 and ${ProductPack.maxUnits} single units ("$name").';
    }
    if (pack.retailPrice.isNegative || pack.retailPrice.isZero) return 'Enter a price for the $name.';
    if (pack.wholesalePrice.isNegative) return 'The wholesale price of the $name cannot be negative.';
  }
  return null;
}

class ProductService {
  final ProductRepository _repository;
  final StockService _stockService;
  final IdGenerator _idGenerator;

  ProductService(this._repository, this._stockService, this._idGenerator);

  Future<List<Product>> getAll() => _repository.getAll();

  /// Creates the product with stock_qty starting at 0, then - only if
  /// [initialStockQty] is nonzero - routes the initial quantity through
  /// StockService.applyMovement(type: 'purchase') so it's never a bare
  /// insert. PHP's equivalent path silently skips logging a movement
  /// for a product's starting quantity; this never does.
  Future<Result<Product>> create({
    required String name,
    required String categoryId,
    required Money retailPrice,
    required Money wholesalePrice,
    required Money costPrice,
    int reorderLevel = 0,
    int initialStockQty = 0,
    String? imagePath,
    String? barcode,
    String? userId,
    // Chemist features (1.0.100): see products_table.dart. The opening batch and expiry go on the initial stock.
    bool prescriptionOnly = false,
    List<ProductPack> packs = const [],
    String? openingBatchNumber,
    String? openingExpiryDate,
    DateTime? openingPurchaseDate,
  }) async {
    if (name.trim().isEmpty) return const Result.failure('Enter a product name.');
    if (categoryId.isEmpty) return const Result.failure('Select a category.');
    if (retailPrice.isNegative || retailPrice.isZero) {
      return const Result.failure('Retail price must be greater than 0.');
    }
    final packProblem = packsProblem(packs);
    if (packProblem != null) return Result.failure(packProblem);
    final openingExpiry = openingExpiryDate?.trim() ?? '';
    if (openingExpiry.isNotEmpty && !isExpiryDate(openingExpiry)) {
      return const Result.failure('Enter the expiry as month and year, MM-YYYY (like 12-2027).');
    }
    if ((openingBatchNumber?.trim().length ?? 0) > maxBatchNumberLength) {
      return const Result.failure('A batch number can be at most $maxBatchNumberLength characters.');
    }

    final existing = await _repository.findByNameAndCategory(name.trim(), categoryId);
    if (existing != null) {
      return const Result.failure('A product with that name already exists in this category.');
    }
    final trimmedBarcode = barcode?.trim();
    if (trimmedBarcode != null && trimmedBarcode.isNotEmpty) {
      final barcodeOwner = await _repository.findByBarcode(trimmedBarcode);
      if (barcodeOwner != null) {
        return Result.failure('"${barcodeOwner.name}" already uses that barcode.');
      }
    }

    final sku = await SkuGenerator.generate(name, _repository, _idGenerator);
    final product = Product(
      id: _idGenerator.newId(),
      sku: sku,
      name: name.trim(),
      categoryId: categoryId,
      imagePath: imagePath,
      barcode: (trimmedBarcode == null || trimmedBarcode.isEmpty) ? null : trimmedBarcode,
      retailPrice: retailPrice,
      wholesalePrice: wholesalePrice,
      costPrice: costPrice,
      stockQty: 0,
      reorderLevel: reorderLevel,
      status: 'active',
      prescriptionOnly: prescriptionOnly,
      packs: [for (final pack in packs) _cleanPack(pack)],
    );
    final id = await _repository.create(product);

    if (initialStockQty != 0) {
      final movementResult = await _stockService.applyMovement(
        productId: id,
        movementType: 'purchase',
        delta: initialStockQty,
        note: 'Initial stock',
        userId: userId,
        batchNumber: openingBatchNumber,
        expiryDate: openingExpiry.isEmpty ? null : openingExpiry,
        purchaseDate: openingPurchaseDate,
      );
      if (movementResult.isFailure) {
        return movementResult.when(
          ok: (_) => Result.ok(product.copyWith(id: id)),
          failure: Result.failure,
        );
      }
    }

    final created = await _repository.findById(id);
    return Result.ok(created ?? product.copyWith(id: id));
  }

  Future<Result<Product>> update({
    required String id,
    required String name,
    required String categoryId,
    required Money retailPrice,
    required Money wholesalePrice,
    required Money costPrice,
    required int reorderLevel,
    String? imagePath,
    String? barcode,
    // Chemist features: null leaves what the product has (the form shows them only while the switch is on).
    bool? prescriptionOnly,
    List<ProductPack>? packs,
  }) async {
    if (name.trim().isEmpty) return const Result.failure('Enter a product name.');
    if (packs != null) {
      final packProblem = packsProblem(packs);
      if (packProblem != null) return Result.failure(packProblem);
    }
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Product not found.');

    final nameOwner = await _repository.findByNameAndCategory(name.trim(), categoryId);
    if (nameOwner != null && nameOwner.id != id) {
      return const Result.failure('A product with that name already exists in this category.');
    }
    final trimmedBarcode = barcode?.trim();
    final normalizedBarcode = (trimmedBarcode == null || trimmedBarcode.isEmpty) ? null : trimmedBarcode;
    if (normalizedBarcode != null) {
      final barcodeOwner = await _repository.findByBarcode(normalizedBarcode);
      if (barcodeOwner != null && barcodeOwner.id != id) {
        return Result.failure('"${barcodeOwner.name}" already uses that barcode.');
      }
    }

    final updated = existing.copyWith(
      name: name.trim(),
      categoryId: categoryId,
      retailPrice: retailPrice,
      wholesalePrice: wholesalePrice,
      costPrice: costPrice,
      reorderLevel: reorderLevel,
      imagePath: imagePath,
      barcode: normalizedBarcode,
      prescriptionOnly: prescriptionOnly ?? existing.prescriptionOnly,
      packs: packs == null ? existing.packs : [for (final pack in packs) _cleanPack(pack)],
    );
    await _repository.update(updated);
    return Result.ok(updated);
  }

  static ProductPack _cleanPack(ProductPack pack) => ProductPack(
        name: pack.name.trim(),
        units: pack.units,
        retailPrice: pack.retailPrice,
        wholesalePrice: pack.wholesalePrice,
      );

  Future<Result<void>> setActive(String id, bool active) async {
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Product not found.');
    await _repository.update(existing.copyWith(status: active ? 'active' : 'disabled'));
    return const Result.ok(null);
  }

  /// Changes only the category; prices, stock and product details stay intact.
  Future<Result<Product>> reassignCategory(String productId, String categoryId) async {
    if (categoryId.isEmpty) return const Result.failure('Choose a category.');
    final product = await _repository.findById(productId);
    if (product == null) return const Result.failure('Product not found.');
    if (product.categoryId == categoryId) return Result.ok(product);
    final duplicate = await _repository.findByNameAndCategory(product.name, categoryId);
    if (duplicate != null && duplicate.id != product.id) {
      return Result.failure('"${product.name}" already exists in that category.');
    }
    final updated = product.copyWith(categoryId: categoryId);
    await _repository.update(updated);
    return Result.ok(updated);
  }

  Future<Result<void>> delete(String id) async {
    final deleted = await _repository.delete(id);
    return deleted
        ? const Result.ok(null)
        : const Result.failure('Product was not found.');
  }
}

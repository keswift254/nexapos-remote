import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:intl/intl.dart';

import '../../core/is_web.dart';
import '../../core/result.dart';
import '../../core/providers.dart';
import '../../data/import/xlsx_catalog_reader.dart';
import '../../data/export/inventory_xlsx.dart';
import '../../domain/entities/category.dart';
import '../../domain/entities/product.dart';
import '../../domain/services/catalog_import_service.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/product_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/stock_purchase_date.dart';
import 'product_form_sheet.dart';
import 'shelf_expiry.dart';
import 'stock_level.dart';
import 'stock_adjustment_sheet.dart';
import 'shop_transfer_dialog.dart';
import '../../domain/entities/user_role.dart';

part 'products_screen.g.dart';

@riverpod
Future<List<Product>> allProducts(Ref ref) {
  return ref.watch(productServiceProvider).getAll();
}

@riverpod
Future<List<Category>> productFormCategories(Ref ref) {
  return ref.watch(categoryServiceProvider).getAll();
}

/// Port of PHP's Inventory page: product list, search, add/edit, and
/// the Adjust Stock action - all routed through
/// ProductService/StockService so the stock_qty invariant holds.
class ProductsScreen extends ConsumerStatefulWidget {
  final bool lowStockOnly;

  const ProductsScreen({super.key, this.lowStockOnly = false});

  @override
  ConsumerState<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends ConsumerState<ProductsScreen> {
  static const _pageSize = 10;

  String _query = '';
  int _page = 0;

  Future<void> _openForm(BuildContext context, {Product? existing}) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => ProductFormSheet(existing: existing),
    );
    ref.invalidate(allProductsProvider);
  }

  Future<void> _openStockAdjustment(
    BuildContext context,
    Product product,
  ) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StockAdjustmentSheet(product: product),
    );
    ref.invalidate(allProductsProvider);
  }

  Future<void> _openShopTransfer(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const ShopTransferDialog(),
    );
    ref.invalidate(allProductsProvider);
    ref.invalidate(productFormCategoriesProvider);
  }

  Future<void> _confirmDelete(Product product) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete product?'),
        content: Text(
          '"${product.name}" will be removed from Inventory. Any past sales that '
          'included it keep showing correctly - this only affects new sales.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final result = await ref.read(productServiceProvider).delete(product.id);
    if (!mounted) return;
    result.when(
      ok: (_) => ref.invalidate(allProductsProvider),
      failure: (message) =>
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message))),
    );
  }

  Future<void> _importCatalog(BuildContext context) async {
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );
    final path = picked?.path;
    if (path == null) return;
    if (!context.mounted) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    Result<CatalogImportSummary> result;
    try {
      final rows = ref.read(xlsxCatalogReaderProvider).read(path);
      final userId = ref.read(sessionProvider)?.id;
      result = await ref
          .read(catalogImportServiceProvider)
          .importRows(rows, userId: userId);
    } catch (e) {
      result = Result.failure('Could not read the file: $e');
    }

    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();

    result.when(
      ok: (summary) {
        ref.invalidate(allProductsProvider);
        ref.invalidate(productFormCategoriesProvider);
        showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('Import complete'),
            content: Text(
              '${summary.created} created, ${summary.updated} updated, '
              '${summary.skipped} skipped, ${summary.duplicatesMerged} duplicate rows merged.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      },
      failure: (message) {
        showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('Import failed'),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _exportInventory(BuildContext context) async {
    try {
      final products = await ref.read(productServiceProvider).getAll();
      final categories = await ref.read(categoryServiceProvider).getAll();
      final purchases = await ref
          .read(appDatabaseProvider)
          .stockMovementsDao
          .allPurchases();
      final bytes = buildInventoryXlsx(
        products,
        categories,
        purchases: purchases,
      );
      final saved = await FilePicker.saveFile(
        fileName:
            'NexaPOS-Inventory-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.xlsx',
        bytes: bytes,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        dialogTitle: 'Export all inventory products',
      );
      if (!context.mounted || saved == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Exported ${products.length} products to Excel.'),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not export inventory: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final productsAsync = ref.watch(allProductsProvider);
    final categoriesAsync = ref.watch(productFormCategoriesProvider);
    final chemistOn = chemistFeaturesOn(ref);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.lowStockOnly ? 'Low Stock' : 'Inventory'),
        actions: [
          // Shop transfer imports from a legacy POS install running on
          // this same machine (its own local MySQL, spawning its own
          // php.exe) and writes local backup files to disk - neither has
          // any meaning from a browser tab, so the entry point itself is
          // hidden on web rather than shown leading to a screen that can
          // only fail (see AutomaticBackupService.runIfDue's own web
          // guard for the equivalent reasoning on the automatic path).
          if (!isWeb && ref.watch(sessionProvider)?.role == UserRole.admin)
            IconButton(
              icon: const Icon(Icons.backup_outlined),
              tooltip: 'Import all data from another POS / Backup and restore',
              onPressed: () => _openShopTransfer(context),
            ),
          IconButton(
            icon: const Icon(Icons.upload_file),
            tooltip: 'Import from Excel',
            onPressed: () => _importCatalog(context),
          ),
          IconButton(
            icon: const Icon(Icons.download_outlined),
            tooltip: 'Export all inventory to Excel',
            onPressed: () => _exportInventory(context),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: TextField(
              decoration: const InputDecoration(
                hintText: 'Search products...',
                prefixIcon: Icon(Icons.search),
                filled: true,
                isDense: true,
              ),
              onChanged: (value) => setState(() {
                _query = value.trim().toLowerCase();
                _page = 0;
              }),
            ),
          ),
        ),
      ),
      body: productsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text('Failed to load products: $error')),
        data: (products) {
          final categories = categoriesAsync.when(
            data: (data) => data,
            loading: () => const <Category>[],
            error: (_, _) => const <Category>[],
          );
          final categoryNames = {for (final c in categories) c.id: c.name};
          // Chemist features: the batch that sells next, beside the price (owner, 2026-12-19)
          final shelfExpiry =
              ref.watch(shelfExpiryProvider).value ??
              const <String, ShelfExpiry>{};
          final today = shelfToday(ref);
          final soonLimit = shelfSoonLimit(ref);
          final scoped = widget.lowStockOnly
              ? products.where((p) => p.isLowStock).toList()
              : products;
          final filtered = _query.isEmpty
              ? scoped
              : scoped
                    .where((p) => p.name.toLowerCase().contains(_query))
                    .toList();

          if (filtered.isEmpty) {
            return Center(
              child: Text(
                widget.lowStockOnly
                    ? 'No products at or below reorder level.'
                    : 'No products found.',
              ),
            );
          }

          final pageCount = (filtered.length / _pageSize).ceil();
          final page = _page.clamp(0, pageCount - 1);
          final pageItems = filtered
              .skip(page * _pageSize)
              .take(_pageSize)
              .toList();

          return Column(
            children: [
              Expanded(
                child: ListView.builder(
                  itemCount: pageItems.length,
                  itemBuilder: (context, index) {
                    final product = pageItems[index];
                    // Chemist features: prescription-only and the packs, after the price
                    final chemistNote = !chemistOn
                        ? ''
                        : [
                            if (product.prescriptionOnly) 'Prescription only',
                            for (final pack in product.packs)
                              '${pack.label} ${pack.retailPrice.format()}',
                          ].map((note) => ' · $note').join();
                    final expiry = chemistOn ? shelfExpiry[product.id] : null;
                    final wideCard = MediaQuery.sizeOf(context).width >= 700;
                    final actions = Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton(
                          onPressed: () =>
                              _openStockAdjustment(context, product),
                          child: const Text('Adjust stock'),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'More product actions',
                          icon: const Icon(Icons.more_vert),
                          onSelected: (action) {
                            if (action == 'edit') {
                              _openForm(context, existing: product);
                            } else if (action == 'delete') {
                              _confirmDelete(product);
                            }
                          },
                          itemBuilder: (menuContext) => [
                            const PopupMenuItem(
                              value: 'edit',
                              child: Text('Edit'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(
                                'Delete',
                                style: TextStyle(
                                  color: Theme.of(menuContext)
                                      .colorScheme
                                      .error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                    return Card(
                      margin: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: wideCard ? 2 : 4,
                      ),
                      child: InkWell(
                        onTap: () => _openForm(context, existing: product),
                        borderRadius: BorderRadius.circular(12),
                        child: Stack(
                          children: [
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                16,
                                wideCard ? 6 : 12,
                                wideCard ? 205 : 8,
                                wideCard ? 6 : 8,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    product.name,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                  const SizedBox(height: 4),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text.rich(
                                        TextSpan(
                                          text:
                                              '${categoryNames[product.categoryId] ?? 'Uncategorized'} · ${product.retailPrice.format()}',
                                          children: [
                                            if (expiry != null) ...[
                                              const TextSpan(text: ' · '),
                                              TextSpan(
                                                text: expiry.label(
                                                  today: today,
                                                  soonLimit: soonLimit,
                                                ),
                                                style: shelfExpiryStyle(
                                                  context,
                                                  expiry,
                                                  today,
                                                  soonLimit: soonLimit,
                                                ),
                                              ),
                                            ],
                                            TextSpan(text: chemistNote),
                                          ],
                                        ),
                                        key: Key(
                                          'inventory-subtitle-${product.id}',
                                        ),
                                      ),
                                      FutureBuilder(
                                        future: ref
                                            .read(appDatabaseProvider)
                                            .stockMovementsDao
                                            .latestPurchaseForProduct(
                                              product.id,
                                            ),
                                        builder: (context, snapshot) {
                                          final purchased =
                                              stockPurchaseDateFromNote(
                                                snapshot.data?.note,
                                              );
                                          final date = purchased == null
                                              ? null
                                              : DateTime.tryParse(purchased);
                                          return date == null
                                              ? const SizedBox.shrink()
                                              : Text(
                                                  'Last purchased: ${DateFormat('d MMM yyyy').format(date)}',
                                                );
                                        },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Text(
                                        '${product.stockQty} in stock',
                                        style: TextStyle(
                                          color: stockLevelColor(
                                            context,
                                            product,
                                          ),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (!product.isActive) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          'Disabled',
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (!wideCard)
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: actions,
                                    ),
                                ],
                              ),
                            ),
                            if (wideCard)
                              Positioned(right: 8, bottom: 4, child: actions),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (pageCount > 1)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        tooltip: 'Previous page',
                        onPressed: page > 0
                            ? () => setState(() => _page = page - 1)
                            : null,
                      ),
                      Text('Page ${page + 1} of $pageCount'),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        tooltip: 'Next page',
                        onPressed: page < pageCount - 1
                            ? () => setState(() => _page = page + 1)
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: () => _openForm(context),
            icon: const Icon(Icons.add),
            label: const Text('Add Product'),
          ),
        ),
      ),
    );
  }
}

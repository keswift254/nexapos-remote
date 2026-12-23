import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/category.dart';
import '../../domain/services/inventory_category_matcher.dart';
import '../../domain/services/product_service.dart';
import '../../domain/services/shop_sections.dart';
import '../products/products_screen.dart'
    show allProductsProvider, productFormCategoriesProvider;

/// Shop sections: inspect the whole inventory before changing any product.
/// Only an explicit Apply writes category assignments; uncertain names stay in
/// the review list until a person chooses a category.
class InventoryCategoryReviewScreen extends ConsumerStatefulWidget {
  const InventoryCategoryReviewScreen({super.key});

  @override
  ConsumerState<InventoryCategoryReviewScreen> createState() =>
      _InventoryCategoryReviewScreenState();
}

class _InventoryCategoryReviewScreenState
    extends ConsumerState<InventoryCategoryReviewScreen> {
  final _selected = <String>{};
  final _chosen = <String, String?>{};
  bool _applying = false;

  Future<void> _apply(
    List<InventoryCategoryMatch> matches,
    List<Category> categories,
  ) async {
    final activeIds = categories
        .where((category) => category.isActive)
        .map((category) => category.id)
        .toSet();
    final changes =
        [
              for (final match in matches)
                if (_selected.contains(match.product.id))
                  (
                    match.product.id,
                    _chosen[match.product.id] ?? match.suggestedCategory?.id,
                  ),
            ]
            .where(
              (change) => change.$2 != null && activeIds.contains(change.$2),
            )
            .toList();
    if (changes.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apply category changes?'),
        content: Text(
          '${changes.length} selected products will move to the categories shown. Their stock and prices will stay the same. Sales reports may change by shop section.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apply changes'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _applying = true);
    var moved = 0;
    final problems = <String>[];
    for (final (productId, categoryId) in changes) {
      final match = matches.firstWhere((item) => item.product.id == productId);
      if (categoryId == match.product.categoryId) continue;
      try {
        final result = await ref
            .read(productServiceProvider)
            .reassignCategory(productId, categoryId!);
        result.when(
          ok: (_) => moved++,
          failure: (message) => problems.add('${match.product.name}: $message'),
        );
      } catch (_) {
        problems.add(
          '${match.product.name}: could not save this change. Try it again.',
        );
      }
    }
    ref.invalidate(allProductsProvider);
    if (!mounted) return;
    setState(() {
      _applying = false;
      _selected.clear();
      _chosen.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          problems.isEmpty
              ? '$moved products moved. Review the remaining items manually.'
              : '$moved moved; ${problems.length} need manual attention. ${problems.first}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(shopSectionsOnProvider).value ?? false;
    final products = ref.watch(allProductsProvider);
    final categories = ref.watch(productFormCategoriesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Review inventory categories')),
      body: !on
          ? const Center(
              child: Text(
                'Turn on Shop sections before reviewing inventory categories.',
              ),
            )
          : products.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) =>
                  Center(child: Text('Could not read inventory: $error')),
              data: (productRows) => categories.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (error, _) =>
                    Center(child: Text('Could not read categories: $error')),
                data: (categoryRows) {
                  final active = categoryRows
                      .where((category) => category.isActive)
                      .toList();
                  final matches = const InventoryCategoryMatcher().review(
                    productRows,
                    categoryRows,
                  );
                  final toReview = matches
                      .where(
                        (match) =>
                            match.status != CategoryMatchStatus.alreadyMatched,
                      )
                      .toList();
                  final suggested = toReview
                      .where(
                        (match) =>
                            match.status == CategoryMatchStatus.suggested,
                      )
                      .toList();
                  if (active.isEmpty) {
                    return const Center(
                      child: Text('Add at least one active category first.'),
                    );
                  }
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '${matches.length - toReview.length} already matched · ${suggested.length} suggested · ${toReview.length - suggested.length} need manual review',
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Nothing changes until you select products and tap Apply. Unclear names stay here for manual selection.',
                            ),
                            if (suggested.isNotEmpty)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  onPressed: _applying
                                      ? null
                                      : () => setState(
                                          () => _selected.addAll(
                                            suggested.map(
                                              (match) => match.product.id,
                                            ),
                                          ),
                                        ),
                                  child: const Text(
                                    'Select confident suggestions',
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: toReview.isEmpty
                            ? const Center(
                                child: Text(
                                  'Every active product has a clear category match.',
                                ),
                              )
                            : ListView.builder(
                                itemCount: toReview.length,
                                itemBuilder: (context, index) {
                                  final match = toReview[index];
                                  final current = categoryRows
                                      .where(
                                        (category) =>
                                            category.id ==
                                            match.product.categoryId,
                                      )
                                      .firstOrNull;
                                  final chosen =
                                      _chosen.containsKey(match.product.id)
                                      ? _chosen[match.product.id]
                                      : match.status ==
                                            CategoryMatchStatus.suggested
                                      ? match.suggestedCategory?.id
                                      : null;
                                  return Card(
                                    key: Key(
                                      'category-review-${match.product.id}',
                                    ),
                                    margin: const EdgeInsets.fromLTRB(
                                      12,
                                      4,
                                      12,
                                      8,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(12),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          CheckboxListTile(
                                            contentPadding: EdgeInsets.zero,
                                            value: _selected.contains(
                                              match.product.id,
                                            ),
                                            onChanged:
                                                _applying || chosen == null
                                                ? null
                                                : (value) => setState(() {
                                                    if (value == true) {
                                                      _selected.add(
                                                        match.product.id,
                                                      );
                                                    } else {
                                                      _selected.remove(
                                                        match.product.id,
                                                      );
                                                    }
                                                  }),
                                            title: Text(match.product.name),
                                            subtitle: Text(
                                              'Currently: ${current?.name ?? 'Missing category'} · ${match.reason}',
                                            ),
                                          ),
                                          DropdownButtonFormField<String>(
                                            key: ValueKey(
                                              'category-choice-${match.product.id}-${chosen ?? 'none'}',
                                            ),
                                            initialValue: chosen,
                                            isExpanded: true,
                                            decoration: const InputDecoration(
                                              labelText: 'Suggested or chosen category',
                                            ),
                                            hint: const Text('Choose manually'),
                                            items: [
                                              for (final category in active)
                                                DropdownMenuItem(
                                                  value: category.id,
                                                  child: Text(
                                                    '${category.name} · ${ShopSection.of(category.section).label}',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                            ],
                                            onChanged: _applying
                                                ? null
                                                : (value) => setState(() {
                                                    _chosen[match.product.id] =
                                                        value;
                                                    if (value != null) {
                                                      _selected.add(
                                                        match.product.id,
                                                      );
                                                    }
                                                  }),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                      SafeArea(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: FilledButton(
                            onPressed: _applying || _selected.isEmpty
                                ? null
                                : () => _apply(toReview, categoryRows),
                            child: Text(
                              _applying
                                  ? 'Applying…'
                                  : 'Apply ${_selected.length} selected changes',
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../domain/entities/category.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/shop_sections.dart';
import '../../domain/services/category_duplicates.dart';
import '../../domain/services/category_merge_service.dart';
import '../../domain/services/product_service.dart';
import '../../core/providers.dart';
import '../products/products_screen.dart' show allProductsProvider;

part 'categories_screen.g.dart';

@riverpod
Future<List<Category>> allCategories(Ref ref) {
  return ref.watch(categoryServiceProvider).getAll();
}

/// Admin/manager port of PHP's Categories page (save_category,
/// update_category, disable_category).
///
/// 2.1.16: with Shop sections on, each category shows its section and the form asks for it.
class CategoriesScreen extends ConsumerWidget {
  const CategoriesScreen({super.key});

  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    Category? existing,
  }) async {
    final controller = TextEditingController(text: existing?.name);
    final sectionsOn = ref.read(shopSectionsOnProvider).value ?? false;
    var section = existing?.section == null
        ? null
        : ShopSection.of(existing!.section);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Add category' : 'Edit category'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Category name'),
              ),
              if (sectionsOn) ...[
                const SizedBox(height: 16),
                DropdownButtonFormField<ShopSection>(
                  key: const Key('category-section'),
                  initialValue: section,
                  decoration: const InputDecoration(
                    labelText: 'Section',
                    border: OutlineInputBorder(),
                  ),
                  hint: const Text('Choose a section'),
                  items: [
                    for (final s in ShopSection.values)
                      DropdownMenuItem(value: s, child: Text(s.label)),
                  ],
                  onChanged: (value) => setDialogState(() => section = value),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null) return;

    final service = ref.read(categoryServiceProvider);
    final chosen = sectionsOn ? section : null;
    final saveResult = existing == null
        ? await service.create(result, section: chosen)
        : await service.update(existing.id, result, section: chosen);

    saveResult.when(
      ok: (_) => ref.invalidate(allCategoriesProvider),
      failure: (message) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message)));
        }
      },
    );
  }

  Future<void> _toggleActive(WidgetRef ref, Category category) async {
    final result = await ref
        .read(categoryServiceProvider)
        .setActive(category.id, !category.isActive);
    result.when(
      ok: (_) => ref.invalidate(allCategoriesProvider),
      failure: (_) {},
    );
  }

  Future<void> _mergeDuplicate(
    BuildContext context,
    WidgetRef ref,
    Category duplicate,
    List<Category> group,
  ) async {
    final choices = group
        .where((category) => category.id != duplicate.id && category.isActive)
        .toList();
    if (choices.isEmpty) return;
    var keepId = choices.first.id;
    final count = (await ref.read(productServiceProvider).getAll())
        .where((product) => product.categoryId == duplicate.id)
        .length;
    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Merge duplicate category?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Move $count products from “${duplicate.name}” to the category you keep. The duplicate will then be removed from the list.',
              ),
              DropdownButtonFormField<String>(
                initialValue: keepId,
                decoration: const InputDecoration(labelText: 'Keep category'),
                items: [
                  for (final choice in choices)
                    DropdownMenuItem(
                      value: choice.id,
                      child: Text(choice.name),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => keepId = value);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Move products and merge'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    final result = await CategoryMergeService(
      ref.read(appDatabaseProvider),
      ref.read(syncMetadataProvider),
      ref.read(clockProvider),
    ).merge(duplicate.id, keepId);
    if (!context.mounted) return;
    result.when(
      ok: (moved) {
        ref.invalidate(allCategoriesProvider);
        ref.invalidate(allProductsProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Merged categories; moved $moved products.')),
        );
      },
      failure: (message) =>
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message))),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categoriesAsync = ref.watch(allCategoriesProvider);
    final sectionsOn = shopSectionsOn(ref);
    return Scaffold(
      appBar: AppBar(title: const Text('Categories')),
      body: categoriesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text('Failed to load categories: $error')),
        data: (categories) {
          final groups = duplicateCategories(categories);
          return ListView.builder(
            itemCount: categories.length,
            itemBuilder: (context, index) {
              final category = categories[index];
              final duplicates = groups[categoryDuplicateKey(category.name)];
              return ListTile(
                tileColor: duplicates == null
                    ? null
                    : Theme.of(context).colorScheme.errorContainer,
                title: Text(category.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (duplicates != null) ...[
                      const Text('Duplicate category · review and merge'),
                      TextButton(
                        onPressed:
                            duplicates.any(
                              (other) =>
                                  other.id != category.id && other.isActive,
                            )
                            ? () => _mergeDuplicate(
                                context,
                                ref,
                                category,
                                duplicates,
                              )
                            : null,
                        child: Text(
                          duplicates.any(
                                (other) =>
                                    other.id != category.id && other.isActive,
                              )
                              ? 'Merge duplicate'
                              : 'Activate a category to keep',
                        ),
                      ),
                    ],
                    if (sectionsOn)
                      Text(
                        category.section == null
                            ? 'No section yet (counted as General store)'
                            : ShopSection.of(category.section).label,
                        key: Key('category-section-${category.id}'),
                      ),
                  ],
                ),
                trailing: Switch(
                  value: category.isActive,
                  onChanged: (_) => _toggleActive(ref, category),
                ),
                onTap: () => _openForm(context, ref, existing: category),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Add Category'),
      ),
    );
  }
}

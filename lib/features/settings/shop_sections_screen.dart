import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/category.dart';
import '../../domain/services/business_settings_service.dart';
import '../../domain/services/category_service.dart';
import '../../domain/services/shop_sections.dart';
import '../../domain/services/shop_settings_gate.dart';
import '../categories/categories_screen.dart' show allCategoriesProvider;
import 'inventory_category_review_screen.dart';

/// Settings > Shop sections (2.1.16, administrators; off until turned on): one switch for the whole shop. On, each
/// category is put in Pharmacy, Cosmetics or General store, an expense can be for one section, and Reports can show one
/// section at a time - Pharmacy also by its own categories.
class ShopSectionsScreen extends ConsumerStatefulWidget {
  const ShopSectionsScreen({super.key});

  @override
  ConsumerState<ShopSectionsScreen> createState() => _ShopSectionsScreenState();
}

class _ShopSectionsScreenState extends ConsumerState<ShopSectionsScreen> {
  bool _saving = false;

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _turn(bool on) async {
    setState(() => _saving = true);
    // the shop's settings are changed on its main device only (the shop server refuses them from any other)
    final refusal = await ref.read(shopSettingsGateProvider).refusal();
    if (!mounted) return;
    if (refusal != null) {
      setState(() => _saving = false);
      _say(refusal);
      return;
    }
    await ref.read(businessSettingsServiceProvider).updateCategorySections(enabled: on);
    // turned on: the usual medicine categories that are in no section yet go in Pharmacy
    final moved = on ? await ref.read(categoryServiceProvider).putMedicineCategoriesInPharmacy() : 0;
    ref.invalidate(allCategoriesProvider);
    if (!mounted) return;
    setState(() => _saving = false);
    _say(on
        ? 'Shop sections are on for this shop.${moved > 0 ? ' $moved medicine ${moved == 1 ? 'category was' : 'categories were'} put in Pharmacy.' : ''}'
        : 'Shop sections are off. The categories keep their sections for when they are turned on again.');
  }

  Future<void> _move(Category category, ShopSection section) async {
    final result = await ref.read(categoryServiceProvider).setSection(category.id, section);
    ref.invalidate(allCategoriesProvider);
    if (!mounted) return;
    result.when(ok: (_) {}, failure: _say);
  }

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(shopSectionsOnProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Shop Sections')),
      body: on.value == null
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    SwitchListTile(
                      key: const Key('shop-sections-switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Shop sections'),
                      subtitle: const Text('Pharmacy, Cosmetics and General store, each with its own reports. '
                          'Applies to every till in this shop.'),
                      value: on.value!,
                      onChanged: _saving ? null : _turn,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'When on, put each category in a section below. Reports then let you see one section at a time '
                      '(Pharmacy also by its own categories), and an expense can be for one section or the whole shop. '
                      'A category with no section is counted as General store.',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (on.value!) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        key: const Key('review-inventory-categories'),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => const InventoryCategoryReviewScreen(),
                        )),
                        icon: const Icon(Icons.auto_awesome_outlined),
                        label: const Text('Review inventory category matches'),
                      ),
                      const SizedBox(height: 12),
                      Text('Categories', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      ...ref.watch(allCategoriesProvider).when(
                            loading: () => const [LinearProgressIndicator()],
                            error: (error, _) => [Text('Could not read the categories: $error')],
                            data: (categories) => categories.isEmpty
                                ? [const Text('The shop has no categories yet. Add them in Categories.')]
                                : [
                                    for (final category in categories)
                                      _CategorySectionRow(
                                        key: Key('section-row-${category.id}'),
                                        category: category,
                                        onChanged: (section) => _move(category, section),
                                      ),
                                  ],
                          ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}

/// A category's name and the section it is in, changed right here.
class _CategorySectionRow extends StatelessWidget {
  const _CategorySectionRow({super.key, required this.category, required this.onChanged});

  final Category category;
  final ValueChanged<ShopSection> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              text: category.name,
              style: theme.textTheme.bodyLarge,
              children: [
                if (!category.isActive) TextSpan(text: '  (disabled)', style: theme.textTheme.bodySmall),
                if (category.section == null)
                  TextSpan(
                    text: '  No section yet',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<ShopSection>(
              key: Key('section-choice-${category.id}'),
              showSelectedIcon: false,
              emptySelectionAllowed: true,
              segments: [
                for (final s in ShopSection.values) ButtonSegment(value: s, label: Text(s.label)),
              ],
              selected: {if (category.section != null) ShopSection.of(category.section)},
              onSelectionChanged: (chosen) {
                if (chosen.isNotEmpty) onChanged(chosen.first);
              },
            ),
          ),
        ],
      ),
    );
  }
}

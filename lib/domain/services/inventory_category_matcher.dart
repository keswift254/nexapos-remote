import '../entities/category.dart';
import '../entities/product.dart';
import 'shop_sections.dart';

enum CategoryMatchStatus { alreadyMatched, suggested, needsReview }

class InventoryCategoryMatch {
  const InventoryCategoryMatch({
    required this.product,
    required this.status,
    required this.reason,
    this.suggestedCategory,
  });

  final Product product;
  final CategoryMatchStatus status;
  final Category? suggestedCategory;
  final String reason;
}

/// Conservative, offline matching. Strong name and known-product matches are
/// proposals only; the owner must review and apply them. Unknown or conflicting
/// names are listed for manual selection instead of being guessed into reports.
class InventoryCategoryMatcher {
  const InventoryCategoryMatcher();

  static final _word = RegExp(r'[a-z0-9]+');
  static const _ignored = {
    'pack',
    'pcs',
    'piece',
    'pieces',
    'box',
    'small',
    'large',
    'new',
    'the',
    'for',
    'with',
    'and',
    'original',
    '500mg',
    '250mg',
    '100ml',
    '500ml',
  };

  // These are product terms, not medical advice. The matcher never decides
  // whether a medicine needs a prescription or changes its sale settings.
  static const _knownTerms = <String, List<String>>{
    'Painkillers': [
      'paracetamol',
      'acetaminophen',
      'ibuprofen',
      'diclofenac',
      'naproxen',
      'aspirin',
      'analgesic',
      'painkiller',
      'pain relief',
      'panadol',
      'mefenamic acid',
      'ketoprofen',
    ],
    'Antibiotics': [
      'amoxicillin',
      'amoxycillin',
      'azithromycin',
      'doxycycline',
      'ciprofloxacin',
      'ceftriaxone',
      'metronidazole',
      'antibiotic',
      'cefixime',
      'cephalexin',
      'erythromycin',
      'cloxacillin',
      'co trimoxazole',
    ],
    'Antimalarials': [
      'artemether',
      'lumefantrine',
      'coartem',
      'malarone',
      'antimalarial',
      'artesunate',
      'cofanart',
      'artefan',
    ],
    'Cough & Cold': [
      'cough syrup',
      'cough mixture',
      'decongestant',
      'cold and flu',
      'flu relief',
    ],
    'Vitamins & Supplements': [
      'multivitamin',
      'vitamin',
      'supplement',
      'folic acid',
      'calcium tablets',
      'zinc tablets',
    ],
    'Antacids': [
      'antacid',
      'omeprazole',
      'pantoprazole',
      'esomeprazole',
      'gaviscon',
      'heartburn',
    ],
    'Anthelmintics': ['albendazole', 'mebendazole', 'praziquantel', 'nil worm'],
    'Antivirals': ['aciclovir', 'acyclovir'],
    'First Aid': [
      'bandage',
      'gauze',
      'plaster',
      'surgical tape',
      'cotton wool',
      'first aid',
    ],
    'Skin Care': [
      'sunscreen',
      'moisturizer',
      'moisturiser',
      'facial cleanser',
      'face wash',
      'skin care',
    ],
    'Baby Care': [
      'baby wipes',
      'diaper',
      'nappy',
      'nappies',
      'infant formula',
      'baby powder',
    ],
    'Hair Care': [
      'shampoo',
      'conditioner',
      'hair oil',
      'hair dye',
      'hair treatment',
    ],
    'Makeup': [
      'lipstick',
      'lip gloss',
      'mascara',
      'foundation makeup',
      'make up',
      'eyeshadow',
      'nail polish',
    ],
    'Fragrances': ['perfume', 'cologne', 'deodorant', 'body spray'],
    'Beverages': [
      'soda',
      'soft drink',
      'juice',
      'bottled water',
      'energy drink',
    ],
    'Snacks': ['biscuit', 'crisps', 'potato chips', 'chocolate bar', 'candy'],
    'Stationery': [
      'notebook',
      'exercise book',
      'ballpoint pen',
      'pencil',
      'eraser',
    ],
    'Household': [
      'detergent',
      'dish soap',
      'laundry soap',
      'bleach',
      'washing powder',
    ],
  };

  // Staff may enter these short forms, but medication abbreviations can be
  // confused with other drugs. They are clues for manual review only.
  static const _shortDrugTerms = <String, List<String>>{
    'Painkillers': ['pcm', 'parac', 'ibu'],
    'Antibiotics': ['amox', 'azi', 'metro'],
    'Antimalarials': ['coart'],
    'Anthelmintics': ['abz'],
  };
  static const _unsafeDrugAbbreviations = {
    'mtx',
    'taf',
    'tdf',
    'dor',
    'tpa',
    'txa',
    'mso4',
  };
  // Shops can name the same category differently. Keep these narrow: a broad
  // label such as “Cream” does not prove a medicine class.
  static const _categoryNames = <String, String>{
    'pain killer': 'painkillers',
    'pain killers': 'painkillers',
    'antimalaria': 'antimalarials',
    'alhelminhics': 'anthelmintics',
    'anthelminthics': 'anthelmintics',
    'dewormers': 'anthelmintics',
    'antiviral': 'antivirals',
    'cough syrups': 'cough and cold',
  };

  static const _pharmacyNames = {
    'Painkillers',
    'Antibiotics',
    'Antimalarials',
    'Cough & Cold',
    'Vitamins & Supplements',
    'Antacids',
    'Anthelmintics',
    'Antivirals',
    'First Aid',
    'Skin Care',
    'Baby Care',
  };
  static const _cosmeticsNames = {'Hair Care', 'Makeup', 'Fragrances'};
  static const _generalNames = {
    'Beverages',
    'Snacks',
    'Stationery',
    'Household',
  };
  static final _pharmacyKeys = _pharmacyNames.map(_normal).toSet();
  static final _cosmeticsKeys = _cosmeticsNames.map(_normal).toSet();
  static final _generalKeys = _generalNames.map(_normal).toSet();

  static String _normal(String value) => _word
      .allMatches(value.toLowerCase().replaceAll('&', ' and '))
      .map((match) => match.group(0)!)
      .join(' ');

  static String _canonical(String value) =>
      _categoryNames[_normal(value)] ?? _normal(value);

  static bool _contains(String haystack, String phrase) =>
      (' $haystack ').contains(' ${_normal(phrase)} ');

  static Iterable<String> _tokens(String value) => _word
      .allMatches(value.toLowerCase())
      .map((match) => match.group(0)!)
      .where(
        (token) =>
            token.length >= 4 &&
            !_ignored.contains(token) &&
            int.tryParse(token) == null,
      )
      .toSet();

  List<InventoryCategoryMatch> review(
    List<Product> products,
    List<Category> categories,
  ) {
    final active = categories.where((category) => category.isActive).toList();
    final byId = {for (final category in active) category.id: category};
    final learned = <String, Map<String, int>>{};
    for (final product in products) {
      if (!product.isActive || !byId.containsKey(product.categoryId)) continue;
      for (final token in _tokens(product.name)) {
        learned
            .putIfAbsent(token, () => {})
            .update(
              product.categoryId,
              (count) => count + 1,
              ifAbsent: () => 1,
            );
      }
    }

    final results = <InventoryCategoryMatch>[];
    for (final product in products.where((product) => product.isActive)) {
      final name = _normal(product.name);
      if (_unsafeDrugAbbreviations.any((term) => _contains(name, term))) {
        results.add(
          InventoryCategoryMatch(
            product: product,
            status: CategoryMatchStatus.needsReview,
            reason: 'This drug abbreviation can refer to different medicines. Confirm the full product name and choose its category manually.',
          ),
        );
        continue;
      }
      final scores = <String, int>{};
      final reasons = <String, String>{};
      for (final category in active) {
        final categoryName = _canonical(category.name);
        if (categoryName.length >= 4 && _contains(name, category.name)) {
          scores[category.id] = 100;
          reasons[category.id] = 'The product name contains the category name.';
        }
        final aliases = _knownTerms.entries.where(
          (entry) => _canonical(entry.key) == categoryName,
        );
        for (final alias in aliases.expand((entry) => entry.value)) {
          if (!_contains(name, alias)) continue;
          final score = alias.contains(' ') ? 96 : 90;
          if (score > (scores[category.id] ?? 0)) {
            scores[category.id] = score;
            reasons[category.id] = 'Recognized “$alias” in the product name.';
          }
        }
        final shortNames = _shortDrugTerms.entries.where(
          (entry) => _canonical(entry.key) == categoryName,
        );
        for (final shortName in shortNames.expand((entry) => entry.value)) {
          if (!_contains(name, shortName)) continue;
          if (72 > (scores[category.id] ?? 0)) {
            scores[category.id] = 72;
            reasons[category.id] =
                '“$shortName” is a short drug name. Confirm the full product name and category manually.';
          }
        }
        for (final token in _tokens(product.name)) {
          final counts = learned[token];
          if (counts == null ||
              counts.length != 1 ||
              (counts[category.id] ?? 0) < 2) {
            continue;
          }
          if (65 > (scores[category.id] ?? 0)) {
            scores[category.id] = 65;
            reasons[category.id] =
                'Similar named products are already in ${category.name}; please check.';
          }
        }
      }
      if (scores.isEmpty) {
        final recognized = {
          ..._knownTerms.entries
              .where(
                (entry) => entry.value.any((term) => _contains(name, term)),
              )
              .map((entry) => entry.key),
          ..._shortDrugTerms.entries
              .where(
                (entry) => entry.value.any((term) => _contains(name, term)),
              )
              .map((entry) => entry.key),
        };
        String reason =
            'No clear match in the shop’s categories. Choose one manually.';
        if (recognized.length == 1) {
          final label = recognized.single;
          final existing = categories
              .where(
                (category) => _canonical(category.name) == _canonical(label),
              )
              .firstOrNull;
          reason = existing == null
              ? 'Looks like $label, but the shop has no such category. Add it or choose another category.'
              : '$label is disabled. Enable it or choose another category.';
        } else if (recognized.length > 1) {
          reason = 'The name looks like more than one product group. Choose its category manually.';
        }
        results.add(
          InventoryCategoryMatch(
            product: product,
            status: CategoryMatchStatus.needsReview,
            reason: reason,
          ),
        );
        continue;
      }
      final ranked = scores.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final best = ranked.first;
      final category = byId[best.key]!;
      final margin = ranked.length == 1 ? 100 : best.value - ranked[1].value;
      final categoryKey = _canonical(category.name);
      final expectedSection = _pharmacyKeys.contains(categoryKey)
          ? ShopSection.pharmacy
          : _cosmeticsKeys.contains(categoryKey)
          ? ShopSection.cosmetics
          : _generalKeys.contains(categoryKey)
          ? ShopSection.general
          : null;
      final sectionProblem =
          expectedSection != null && category.section != expectedSection.code;
      final confident = best.value >= 90 && margin >= 15 && !sectionProblem;
      if (best.key == product.categoryId && confident) {
        results.add(
          InventoryCategoryMatch(
            product: product,
            status: CategoryMatchStatus.alreadyMatched,
            suggestedCategory: category,
            reason: reasons[best.key]!,
          ),
        );
      } else {
        results.add(
          InventoryCategoryMatch(
            product: product,
            status: confident
                ? CategoryMatchStatus.suggested
                : CategoryMatchStatus.needsReview,
            suggestedCategory: category,
            reason: sectionProblem
                ? '${category.name} is in ${ShopSection.of(category.section).label}; put it in ${expectedSection.label} in Shop sections first.'
                : best.value == 72 &&
                      (ranked.length == 1 || ranked[1].value < 72)
                ? reasons[best.key]!
                : margin < 15
                ? 'Several categories match. Choose the right one manually.'
                : reasons[best.key]!,
          ),
        );
      }
    }
    return results;
  }
}

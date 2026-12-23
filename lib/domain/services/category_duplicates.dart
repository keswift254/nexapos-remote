import '../entities/category.dart';

String categoryDuplicateKey(String name) {
  final key = name
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();
  return switch (key) {
    'pain killer' || 'pain killers' => 'painkillers',
    'antimalaria' => 'antimalarials',
    'alhelminhics' || 'anthelminthics' => 'anthelmintics',
    'cough syrups' => 'cough and cold',
    _ => key,
  };
}

Map<String, List<Category>> duplicateCategories(List<Category> categories) {
  final groups = <String, List<Category>>{};
  for (final category in categories) {
    groups
        .putIfAbsent(categoryDuplicateKey(category.name), () => [])
        .add(category);
  }
  return Map.fromEntries(
    groups.entries.where(
      (entry) => entry.key.isNotEmpty && entry.value.length > 1,
    ),
  );
}

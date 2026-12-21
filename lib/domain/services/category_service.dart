import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/id_generator.dart';
import '../../data/repositories/category_repository_impl.dart';
import '../entities/category.dart';
import '../repositories/category_repository.dart';
import 'shop_sections.dart';
import 'category_duplicates.dart';

part 'category_service.g.dart';

@Riverpod(keepAlive: true)
CategoryService categoryService(Ref ref) {
  return CategoryService(
    ref.watch(categoryRepositoryProvider),
    ref.watch(idGeneratorProvider),
  );
}

/// The usual medicine categories, added when Chemist features are turned on (owner, 2026-12-19).
const commonMedicineCategories = [
  'Painkillers',
  'Antibiotics',
  'Antimalarials',
  'Cough & Cold',
  'Vitamins & Supplements',
  'Antacids',
  'First Aid',
  'Skin Care',
  'Baby Care',
];

class CategoryService {
  final CategoryRepository _repository;
  final IdGenerator _idGenerator;

  CategoryService(this._repository, this._idGenerator);

  Future<List<Category>> getAll() => _repository.getAll();

  /// [section] (Shop sections, 2.1.16): the section it goes in, or null to leave it unchosen.
  Future<Result<Category>> create(String name, {ShopSection? section}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const Result.failure('Enter a category name.');
    final existing = (await _repository.getAll())
        .where(
          (category) =>
              categoryDuplicateKey(category.name) ==
              categoryDuplicateKey(trimmed),
        )
        .firstOrNull;
    if (existing != null) {
      return const Result.failure('A category with that name already exists.');
    }
    final category = Category(
      id: _idGenerator.newId(),
      name: trimmed,
      status: 'active',
      section: section?.code,
    );
    await _repository.create(category);
    return Result.ok(category);
  }

  /// Adds each of [names] that the shop does not have yet, matched by name whatever the capitals - also against a
  /// disabled category, which stays as the owner left it. Each is added at most once, so turning Chemist features on
  /// again (or on a second till after the first one's categories synced) makes no duplicates. Returns how many were
  /// added.
  ///
  /// [section]: the section each added category goes in (the medicine categories go in Pharmacy).
  Future<int> addMissing(List<String> names, {ShopSection? section}) async {
    final have = {
      for (final c in await _repository.getAll()) categoryDuplicateKey(c.name),
    };
    var added = 0;
    for (final name in names) {
      final key = categoryDuplicateKey(name);
      if (key.isEmpty || have.contains(key)) continue;
      await _repository.create(
        Category(
          id: _idGenerator.newId(),
          name: name.trim(),
          status: 'active',
          section: section?.code,
        ),
      );
      have.add(key);
      added++;
    }
    return added;
  }

  /// [section] (Shop sections): the section to move it to; null leaves its section as it is.
  Future<Result<Category>> update(
    String id,
    String name, {
    ShopSection? section,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const Result.failure('Enter a category name.');
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Category not found.');
    final nameOwner = (await _repository.getAll())
        .where(
          (category) =>
              categoryDuplicateKey(category.name) ==
              categoryDuplicateKey(trimmed),
        )
        .firstOrNull;
    if (nameOwner != null && nameOwner.id != id) {
      return const Result.failure('A category with that name already exists.');
    }
    final updated = existing.copyWith(
      name: trimmed,
      section: section?.code ?? existing.section,
    );
    await _repository.update(updated);
    return Result.ok(updated);
  }

  /// Shop sections: puts the category in [section].
  Future<Result<void>> setSection(String id, ShopSection section) async {
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Category not found.');
    if (existing.section == section.code) return const Result.ok(null);
    await _repository.update(existing.copyWith(section: section.code));
    return const Result.ok(null);
  }

  /// When Shop sections are turned on: each of the usual medicine categories (by name, whatever the capitals) that is in
  /// no section yet goes in Pharmacy. A category already in a section stays where the owner put it. Returns how many.
  Future<int> putMedicineCategoriesInPharmacy() async {
    final medicines = {
      for (final name in commonMedicineCategories) name.toLowerCase(),
    };
    var moved = 0;
    for (final category in await _repository.getAll()) {
      if (category.section != null ||
          !medicines.contains(category.name.trim().toLowerCase())) {
        continue;
      }
      await _repository.update(
        category.copyWith(section: ShopSection.pharmacy.code),
      );
      moved++;
    }
    return moved;
  }

  Future<Result<void>> setActive(String id, bool active) async {
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Category not found.');
    await _repository.update(
      existing.copyWith(status: active ? 'active' : 'disabled'),
    );
    return const Result.ok(null);
  }
}

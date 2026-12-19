import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/id_generator.dart';
import '../../data/repositories/category_repository_impl.dart';
import '../entities/category.dart';
import '../repositories/category_repository.dart';

part 'category_service.g.dart';

@Riverpod(keepAlive: true)
CategoryService categoryService(Ref ref) {
  return CategoryService(ref.watch(categoryRepositoryProvider), ref.watch(idGeneratorProvider));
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

  Future<Result<Category>> create(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const Result.failure('Enter a category name.');
    final existing = await _repository.findByName(trimmed);
    if (existing != null) {
      return const Result.failure('A category with that name already exists.');
    }
    final category = Category(id: _idGenerator.newId(), name: trimmed, status: 'active');
    await _repository.create(category);
    return Result.ok(category);
  }

  /// Adds each of [names] that the shop does not have yet, matched by name whatever the capitals - also against a
  /// disabled category, which stays as the owner left it. Each is added at most once, so turning Chemist features on
  /// again (or on a second till after the first one's categories synced) makes no duplicates. Returns how many were
  /// added.
  Future<int> addMissing(List<String> names) async {
    final have = {for (final c in await _repository.getAll()) c.name.trim().toLowerCase()};
    var added = 0;
    for (final name in names) {
      final key = name.trim().toLowerCase();
      if (key.isEmpty || have.contains(key)) continue;
      await _repository.create(Category(id: _idGenerator.newId(), name: name.trim(), status: 'active'));
      have.add(key);
      added++;
    }
    return added;
  }

  Future<Result<Category>> update(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const Result.failure('Enter a category name.');
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Category not found.');
    final nameOwner = await _repository.findByName(trimmed);
    if (nameOwner != null && nameOwner.id != id) {
      return const Result.failure('A category with that name already exists.');
    }
    final updated = existing.copyWith(name: trimmed);
    await _repository.update(updated);
    return Result.ok(updated);
  }

  Future<Result<void>> setActive(String id, bool active) async {
    final existing = await _repository.findById(id);
    if (existing == null) return const Result.failure('Category not found.');
    await _repository.update(existing.copyWith(status: active ? 'active' : 'disabled'));
    return const Result.ok(null);
  }
}

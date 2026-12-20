import 'package:freezed_annotation/freezed_annotation.dart';

part 'category.freezed.dart';

@freezed
abstract class Category with _$Category {
  const factory Category({
    required String id,
    required String name,
    required String status,
    // 2.1.16, Shop sections: 'pharmacy', 'cosmetics' or 'general' (null = not chosen, counted as General store).
    String? section,
  }) = _Category;

  const Category._();

  bool get isActive => status == 'active';
}

// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'sale_item.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$SaleItem {

 String get id; String get saleId; String? get productId; String get itemName; int get quantity; Money get unitPrice; Money get costPrice; Money get lineTotal; String? get refundOfItemId; String? get packName; int? get packUnits; String? get priceType;
/// Create a copy of SaleItem
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SaleItemCopyWith<SaleItem> get copyWith => _$SaleItemCopyWithImpl<SaleItem>(this as SaleItem, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as SaleItem;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SaleItem&&(identical(other.id, _this.id) || other.id == _this.id)&&(identical(other.saleId, _this.saleId) || other.saleId == _this.saleId)&&(identical(other.productId, _this.productId) || other.productId == _this.productId)&&(identical(other.itemName, _this.itemName) || other.itemName == _this.itemName)&&(identical(other.quantity, _this.quantity) || other.quantity == _this.quantity)&&(identical(other.unitPrice, _this.unitPrice) || other.unitPrice == _this.unitPrice)&&(identical(other.costPrice, _this.costPrice) || other.costPrice == _this.costPrice)&&(identical(other.lineTotal, _this.lineTotal) || other.lineTotal == _this.lineTotal)&&(identical(other.refundOfItemId, _this.refundOfItemId) || other.refundOfItemId == _this.refundOfItemId)&&(identical(other.packName, _this.packName) || other.packName == _this.packName)&&(identical(other.packUnits, _this.packUnits) || other.packUnits == _this.packUnits)&&(identical(other.priceType, _this.priceType) || other.priceType == _this.priceType));
}


@override
int get hashCode {
  final _this = this as SaleItem;
  return Object.hash(runtimeType,_this.id,_this.saleId,_this.productId,_this.itemName,_this.quantity,_this.unitPrice,_this.costPrice,_this.lineTotal,_this.refundOfItemId,_this.packName,_this.packUnits,_this.priceType);
}

@override
String toString() {
  final _this = this as SaleItem;
  return 'SaleItem(id: ${_this.id}, saleId: ${_this.saleId}, productId: ${_this.productId}, itemName: ${_this.itemName}, quantity: ${_this.quantity}, unitPrice: ${_this.unitPrice}, costPrice: ${_this.costPrice}, lineTotal: ${_this.lineTotal}, refundOfItemId: ${_this.refundOfItemId}, packName: ${_this.packName}, packUnits: ${_this.packUnits}, priceType: ${_this.priceType})';
}


}

/// @nodoc
abstract mixin class $SaleItemCopyWith<$Res>  {
  factory $SaleItemCopyWith(SaleItem value, $Res Function(SaleItem) _then) = _$SaleItemCopyWithImpl;
@useResult
$Res call({
 String id, String saleId, String? productId, String itemName, int quantity, Money unitPrice, Money costPrice, Money lineTotal, String? refundOfItemId, String? packName, int? packUnits, String? priceType
});




}
/// @nodoc
class _$SaleItemCopyWithImpl<$Res>
    implements $SaleItemCopyWith<$Res> {
  _$SaleItemCopyWithImpl(this._self, this._then);

  final SaleItem _self;
  final $Res Function(SaleItem) _then;

/// Create a copy of SaleItem
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? id = null,Object? saleId = null,Object? productId = freezed,Object? itemName = null,Object? quantity = null,Object? unitPrice = null,Object? costPrice = null,Object? lineTotal = null,Object? refundOfItemId = freezed,Object? packName = freezed,Object? packUnits = freezed,Object? priceType = freezed,}) {
  return _then(SaleItem(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,saleId: null == saleId ? _self.saleId : saleId // ignore: cast_nullable_to_non_nullable
as String,productId: freezed == productId ? _self.productId : productId // ignore: cast_nullable_to_non_nullable
as String?,itemName: null == itemName ? _self.itemName : itemName // ignore: cast_nullable_to_non_nullable
as String,quantity: null == quantity ? _self.quantity : quantity // ignore: cast_nullable_to_non_nullable
as int,unitPrice: null == unitPrice ? _self.unitPrice : unitPrice // ignore: cast_nullable_to_non_nullable
as Money,costPrice: null == costPrice ? _self.costPrice : costPrice // ignore: cast_nullable_to_non_nullable
as Money,lineTotal: null == lineTotal ? _self.lineTotal : lineTotal // ignore: cast_nullable_to_non_nullable
as Money,refundOfItemId: freezed == refundOfItemId ? _self.refundOfItemId : refundOfItemId // ignore: cast_nullable_to_non_nullable
as String?,packName: freezed == packName ? _self.packName : packName // ignore: cast_nullable_to_non_nullable
as String?,packUnits: freezed == packUnits ? _self.packUnits : packUnits // ignore: cast_nullable_to_non_nullable
as int?,priceType: freezed == priceType ? _self.priceType : priceType // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

}


/// Adds pattern-matching-related methods to [SaleItem].
extension SaleItemPatterns on SaleItem {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _SaleItem value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _SaleItem() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _SaleItem value)  $default,){
final _that = this;
switch (_that) {
case _SaleItem():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _SaleItem value)?  $default,){
final _that = this;
switch (_that) {
case _SaleItem() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( String id,  String saleId,  String? productId,  String itemName,  int quantity,  Money unitPrice,  Money costPrice,  Money lineTotal,  String? refundOfItemId,  String? packName,  int? packUnits,  String? priceType)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _SaleItem() when $default != null:
return $default(_that.id,_that.saleId,_that.productId,_that.itemName,_that.quantity,_that.unitPrice,_that.costPrice,_that.lineTotal,_that.refundOfItemId,_that.packName,_that.packUnits,_that.priceType);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( String id,  String saleId,  String? productId,  String itemName,  int quantity,  Money unitPrice,  Money costPrice,  Money lineTotal,  String? refundOfItemId,  String? packName,  int? packUnits,  String? priceType)  $default,) {final _that = this;
switch (_that) {
case _SaleItem():
return $default(_that.id,_that.saleId,_that.productId,_that.itemName,_that.quantity,_that.unitPrice,_that.costPrice,_that.lineTotal,_that.refundOfItemId,_that.packName,_that.packUnits,_that.priceType);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( String id,  String saleId,  String? productId,  String itemName,  int quantity,  Money unitPrice,  Money costPrice,  Money lineTotal,  String? refundOfItemId,  String? packName,  int? packUnits,  String? priceType)?  $default,) {final _that = this;
switch (_that) {
case _SaleItem() when $default != null:
return $default(_that.id,_that.saleId,_that.productId,_that.itemName,_that.quantity,_that.unitPrice,_that.costPrice,_that.lineTotal,_that.refundOfItemId,_that.packName,_that.packUnits,_that.priceType);case _:
  return null;

}
}

}

/// @nodoc


class _SaleItem extends SaleItem {
  const _SaleItem({required this.id, required this.saleId, this.productId, required this.itemName, required this.quantity, required this.unitPrice, required this.costPrice, required this.lineTotal, this.refundOfItemId, this.packName, this.packUnits, this.priceType}): super._();
  

@override final  String id;
@override final  String saleId;
@override final  String? productId;
@override final  String itemName;
@override final  int quantity;
@override final  Money unitPrice;
@override final  Money costPrice;
@override final  Money lineTotal;
@override final  String? refundOfItemId;
@override final  String? packName;
@override final  int? packUnits;
@override final  String? priceType;

/// Create a copy of SaleItem
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$SaleItemCopyWith<_SaleItem> get copyWith => __$SaleItemCopyWithImpl<_SaleItem>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _SaleItem&&(identical(other.id, id) || other.id == id)&&(identical(other.saleId, saleId) || other.saleId == saleId)&&(identical(other.productId, productId) || other.productId == productId)&&(identical(other.itemName, itemName) || other.itemName == itemName)&&(identical(other.quantity, quantity) || other.quantity == quantity)&&(identical(other.unitPrice, unitPrice) || other.unitPrice == unitPrice)&&(identical(other.costPrice, costPrice) || other.costPrice == costPrice)&&(identical(other.lineTotal, lineTotal) || other.lineTotal == lineTotal)&&(identical(other.refundOfItemId, refundOfItemId) || other.refundOfItemId == refundOfItemId)&&(identical(other.packName, packName) || other.packName == packName)&&(identical(other.packUnits, packUnits) || other.packUnits == packUnits)&&(identical(other.priceType, priceType) || other.priceType == priceType));
}


@override
int get hashCode {
    return Object.hash(runtimeType,id,saleId,productId,itemName,quantity,unitPrice,costPrice,lineTotal,refundOfItemId,packName,packUnits,priceType);
}

@override
String toString() {
    return 'SaleItem(id: $id, saleId: $saleId, productId: $productId, itemName: $itemName, quantity: $quantity, unitPrice: $unitPrice, costPrice: $costPrice, lineTotal: $lineTotal, refundOfItemId: $refundOfItemId, packName: $packName, packUnits: $packUnits, priceType: $priceType)';
}


}

/// @nodoc
abstract mixin class _$SaleItemCopyWith<$Res> implements $SaleItemCopyWith<$Res> {
  factory _$SaleItemCopyWith(_SaleItem value, $Res Function(_SaleItem) _then) = __$SaleItemCopyWithImpl;
@override @useResult
$Res call({
 String id, String saleId, String? productId, String itemName, int quantity, Money unitPrice, Money costPrice, Money lineTotal, String? refundOfItemId, String? packName, int? packUnits, String? priceType
});




}
/// @nodoc
class __$SaleItemCopyWithImpl<$Res>
    implements _$SaleItemCopyWith<$Res> {
  __$SaleItemCopyWithImpl(this._self, this._then);

  final _SaleItem _self;
  final $Res Function(_SaleItem) _then;

/// Create a copy of SaleItem
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? id = null,Object? saleId = null,Object? productId = freezed,Object? itemName = null,Object? quantity = null,Object? unitPrice = null,Object? costPrice = null,Object? lineTotal = null,Object? refundOfItemId = freezed,Object? packName = freezed,Object? packUnits = freezed,Object? priceType = freezed,}) {
  return _then(_SaleItem(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,saleId: null == saleId ? _self.saleId : saleId // ignore: cast_nullable_to_non_nullable
as String,productId: freezed == productId ? _self.productId : productId // ignore: cast_nullable_to_non_nullable
as String?,itemName: null == itemName ? _self.itemName : itemName // ignore: cast_nullable_to_non_nullable
as String,quantity: null == quantity ? _self.quantity : quantity // ignore: cast_nullable_to_non_nullable
as int,unitPrice: null == unitPrice ? _self.unitPrice : unitPrice // ignore: cast_nullable_to_non_nullable
as Money,costPrice: null == costPrice ? _self.costPrice : costPrice // ignore: cast_nullable_to_non_nullable
as Money,lineTotal: null == lineTotal ? _self.lineTotal : lineTotal // ignore: cast_nullable_to_non_nullable
as Money,refundOfItemId: freezed == refundOfItemId ? _self.refundOfItemId : refundOfItemId // ignore: cast_nullable_to_non_nullable
as String?,packName: freezed == packName ? _self.packName : packName // ignore: cast_nullable_to_non_nullable
as String?,packUnits: freezed == packUnits ? _self.packUnits : packUnits // ignore: cast_nullable_to_non_nullable
as int?,priceType: freezed == priceType ? _self.priceType : priceType // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

// dart format on

// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'rc.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$RcEventDto {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RcEventDto);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'RcEventDto()';
}


}

/// @nodoc
class $RcEventDtoCopyWith<$Res>  {
$RcEventDtoCopyWith(RcEventDto _, $Res Function(RcEventDto) __);
}


/// Adds pattern-matching-related methods to [RcEventDto].
extension RcEventDtoPatterns on RcEventDto {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( RcEventDto_ControlledStart value)?  controlledStart,TResult Function( RcEventDto_ControlledStop value)?  controlledStop,TResult Function( RcEventDto_InjectError value)?  injectError,TResult Function( RcEventDto_ControlledLost value)?  controlledLost,required TResult orElse(),}){
final _that = this;
switch (_that) {
case RcEventDto_ControlledStart() when controlledStart != null:
return controlledStart(_that);case RcEventDto_ControlledStop() when controlledStop != null:
return controlledStop(_that);case RcEventDto_InjectError() when injectError != null:
return injectError(_that);case RcEventDto_ControlledLost() when controlledLost != null:
return controlledLost(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( RcEventDto_ControlledStart value)  controlledStart,required TResult Function( RcEventDto_ControlledStop value)  controlledStop,required TResult Function( RcEventDto_InjectError value)  injectError,required TResult Function( RcEventDto_ControlledLost value)  controlledLost,}){
final _that = this;
switch (_that) {
case RcEventDto_ControlledStart():
return controlledStart(_that);case RcEventDto_ControlledStop():
return controlledStop(_that);case RcEventDto_InjectError():
return injectError(_that);case RcEventDto_ControlledLost():
return controlledLost(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( RcEventDto_ControlledStart value)?  controlledStart,TResult? Function( RcEventDto_ControlledStop value)?  controlledStop,TResult? Function( RcEventDto_InjectError value)?  injectError,TResult? Function( RcEventDto_ControlledLost value)?  controlledLost,}){
final _that = this;
switch (_that) {
case RcEventDto_ControlledStart() when controlledStart != null:
return controlledStart(_that);case RcEventDto_ControlledStop() when controlledStop != null:
return controlledStop(_that);case RcEventDto_InjectError() when injectError != null:
return injectError(_that);case RcEventDto_ControlledLost() when controlledLost != null:
return controlledLost(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String peer)?  controlledStart,TResult Function( String peer,  String reason)?  controlledStop,TResult Function( String message)?  injectError,TResult Function( String peer)?  controlledLost,required TResult orElse(),}) {final _that = this;
switch (_that) {
case RcEventDto_ControlledStart() when controlledStart != null:
return controlledStart(_that.peer);case RcEventDto_ControlledStop() when controlledStop != null:
return controlledStop(_that.peer,_that.reason);case RcEventDto_InjectError() when injectError != null:
return injectError(_that.message);case RcEventDto_ControlledLost() when controlledLost != null:
return controlledLost(_that.peer);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String peer)  controlledStart,required TResult Function( String peer,  String reason)  controlledStop,required TResult Function( String message)  injectError,required TResult Function( String peer)  controlledLost,}) {final _that = this;
switch (_that) {
case RcEventDto_ControlledStart():
return controlledStart(_that.peer);case RcEventDto_ControlledStop():
return controlledStop(_that.peer,_that.reason);case RcEventDto_InjectError():
return injectError(_that.message);case RcEventDto_ControlledLost():
return controlledLost(_that.peer);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String peer)?  controlledStart,TResult? Function( String peer,  String reason)?  controlledStop,TResult? Function( String message)?  injectError,TResult? Function( String peer)?  controlledLost,}) {final _that = this;
switch (_that) {
case RcEventDto_ControlledStart() when controlledStart != null:
return controlledStart(_that.peer);case RcEventDto_ControlledStop() when controlledStop != null:
return controlledStop(_that.peer,_that.reason);case RcEventDto_InjectError() when injectError != null:
return injectError(_that.message);case RcEventDto_ControlledLost() when controlledLost != null:
return controlledLost(_that.peer);case _:
  return null;

}
}

}

/// @nodoc


class RcEventDto_ControlledStart extends RcEventDto {
  const RcEventDto_ControlledStart({required this.peer}): super._();
  

/// 控制方设备代码
 final  String peer;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$RcEventDto_ControlledStartCopyWith<RcEventDto_ControlledStart> get copyWith => _$RcEventDto_ControlledStartCopyWithImpl<RcEventDto_ControlledStart>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RcEventDto_ControlledStart&&(identical(other.peer, peer) || other.peer == peer));
}


@override
int get hashCode => Object.hash(runtimeType,peer);

@override
String toString() {
  return 'RcEventDto.controlledStart(peer: $peer)';
}


}

/// @nodoc
abstract mixin class $RcEventDto_ControlledStartCopyWith<$Res> implements $RcEventDtoCopyWith<$Res> {
  factory $RcEventDto_ControlledStartCopyWith(RcEventDto_ControlledStart value, $Res Function(RcEventDto_ControlledStart) _then) = _$RcEventDto_ControlledStartCopyWithImpl;
@useResult
$Res call({
 String peer
});




}
/// @nodoc
class _$RcEventDto_ControlledStartCopyWithImpl<$Res>
    implements $RcEventDto_ControlledStartCopyWith<$Res> {
  _$RcEventDto_ControlledStartCopyWithImpl(this._self, this._then);

  final RcEventDto_ControlledStart _self;
  final $Res Function(RcEventDto_ControlledStart) _then;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? peer = null,}) {
  return _then(RcEventDto_ControlledStart(
peer: null == peer ? _self.peer : peer // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class RcEventDto_ControlledStop extends RcEventDto {
  const RcEventDto_ControlledStop({required this.peer, required this.reason}): super._();
  

/// 控制方设备代码
 final  String peer;
/// 结束原因（控制方主动断开 / 一键断开 / 授权撤销 / 协议违规 / 注入失败…）
 final  String reason;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$RcEventDto_ControlledStopCopyWith<RcEventDto_ControlledStop> get copyWith => _$RcEventDto_ControlledStopCopyWithImpl<RcEventDto_ControlledStop>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RcEventDto_ControlledStop&&(identical(other.peer, peer) || other.peer == peer)&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,peer,reason);

@override
String toString() {
  return 'RcEventDto.controlledStop(peer: $peer, reason: $reason)';
}


}

/// @nodoc
abstract mixin class $RcEventDto_ControlledStopCopyWith<$Res> implements $RcEventDtoCopyWith<$Res> {
  factory $RcEventDto_ControlledStopCopyWith(RcEventDto_ControlledStop value, $Res Function(RcEventDto_ControlledStop) _then) = _$RcEventDto_ControlledStopCopyWithImpl;
@useResult
$Res call({
 String peer, String reason
});




}
/// @nodoc
class _$RcEventDto_ControlledStopCopyWithImpl<$Res>
    implements $RcEventDto_ControlledStopCopyWith<$Res> {
  _$RcEventDto_ControlledStopCopyWithImpl(this._self, this._then);

  final RcEventDto_ControlledStop _self;
  final $Res Function(RcEventDto_ControlledStop) _then;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? peer = null,Object? reason = null,}) {
  return _then(RcEventDto_ControlledStop(
peer: null == peer ? _self.peer : peer // ignore: cast_nullable_to_non_nullable
as String,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class RcEventDto_InjectError extends RcEventDto {
  const RcEventDto_InjectError({required this.message}): super._();
  

/// 错误描述（RC-004 + 引导文案）
 final  String message;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$RcEventDto_InjectErrorCopyWith<RcEventDto_InjectError> get copyWith => _$RcEventDto_InjectErrorCopyWithImpl<RcEventDto_InjectError>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RcEventDto_InjectError&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode => Object.hash(runtimeType,message);

@override
String toString() {
  return 'RcEventDto.injectError(message: $message)';
}


}

/// @nodoc
abstract mixin class $RcEventDto_InjectErrorCopyWith<$Res> implements $RcEventDtoCopyWith<$Res> {
  factory $RcEventDto_InjectErrorCopyWith(RcEventDto_InjectError value, $Res Function(RcEventDto_InjectError) _then) = _$RcEventDto_InjectErrorCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$RcEventDto_InjectErrorCopyWithImpl<$Res>
    implements $RcEventDto_InjectErrorCopyWith<$Res> {
  _$RcEventDto_InjectErrorCopyWithImpl(this._self, this._then);

  final RcEventDto_InjectError _self;
  final $Res Function(RcEventDto_InjectError) _then;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(RcEventDto_InjectError(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class RcEventDto_ControlledLost extends RcEventDto {
  const RcEventDto_ControlledLost({required this.peer}): super._();
  

/// 被控端设备代码
 final  String peer;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$RcEventDto_ControlledLostCopyWith<RcEventDto_ControlledLost> get copyWith => _$RcEventDto_ControlledLostCopyWithImpl<RcEventDto_ControlledLost>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RcEventDto_ControlledLost&&(identical(other.peer, peer) || other.peer == peer));
}


@override
int get hashCode => Object.hash(runtimeType,peer);

@override
String toString() {
  return 'RcEventDto.controlledLost(peer: $peer)';
}


}

/// @nodoc
abstract mixin class $RcEventDto_ControlledLostCopyWith<$Res> implements $RcEventDtoCopyWith<$Res> {
  factory $RcEventDto_ControlledLostCopyWith(RcEventDto_ControlledLost value, $Res Function(RcEventDto_ControlledLost) _then) = _$RcEventDto_ControlledLostCopyWithImpl;
@useResult
$Res call({
 String peer
});




}
/// @nodoc
class _$RcEventDto_ControlledLostCopyWithImpl<$Res>
    implements $RcEventDto_ControlledLostCopyWith<$Res> {
  _$RcEventDto_ControlledLostCopyWithImpl(this._self, this._then);

  final RcEventDto_ControlledLost _self;
  final $Res Function(RcEventDto_ControlledLost) _then;

/// Create a copy of RcEventDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? peer = null,}) {
  return _then(RcEventDto_ControlledLost(
peer: null == peer ? _self.peer : peer // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on

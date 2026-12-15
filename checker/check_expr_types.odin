package checker

CallArgumentError :: enum i32 {
	CallArgumentError_None,
	CallArgumentError_NoneProcedureType,
	CallArgumentError_WrongTypes,
	CallArgumentError_NonVariadicExpand,
	CallArgumentError_VariadicTuple,
	CallArgumentError_MultipleVariadicExpand,
	CallArgumentError_AmbiguousPolymorphicVariadic,
	CallArgumentError_ArgumentCount,
	CallArgumentError_TooFewArguments,
	CallArgumentError_TooManyArguments,
	CallArgumentError_InvalidFieldValue,
	CallArgumentError_ParameterNotFound,
	CallArgumentError_ParameterMissing,
	CallArgumentError_DuplicateParameter,
	CallArgumentError_NoneConstantParameter,
	CallArgumentError_OutOfOrderParameters,
	CallArgumentError_MAX,
}

CallArgumentError_None :: CallArgumentError.CallArgumentError_None
CallArgumentError_NoneProcedureType ::
	CallArgumentError.CallArgumentError_NoneProcedureType
CallArgumentError_WrongTypes :: CallArgumentError.CallArgumentError_WrongTypes
CallArgumentError_NonVariadicExpand ::
	CallArgumentError.CallArgumentError_NonVariadicExpand
CallArgumentError_VariadicTuple ::
	CallArgumentError.CallArgumentError_VariadicTuple
CallArgumentError_MultipleVariadicExpand ::
	CallArgumentError.CallArgumentError_MultipleVariadicExpand
CallArgumentError_AmbiguousPolymorphicVariadic ::
	CallArgumentError.CallArgumentError_AmbiguousPolymorphicVariadic
CallArgumentError_ArgumentCount ::
	CallArgumentError.CallArgumentError_ArgumentCount
CallArgumentError_TooFewArguments ::
	CallArgumentError.CallArgumentError_TooFewArguments
CallArgumentError_TooManyArguments ::
	CallArgumentError.CallArgumentError_TooManyArguments
CallArgumentError_InvalidFieldValue ::
	CallArgumentError.CallArgumentError_InvalidFieldValue
CallArgumentError_ParameterNotFound ::
	CallArgumentError.CallArgumentError_ParameterNotFound
CallArgumentError_ParameterMissing ::
	CallArgumentError.CallArgumentError_ParameterMissing
CallArgumentError_DuplicateParameter ::
	CallArgumentError.CallArgumentError_DuplicateParameter
CallArgumentError_NoneConstantParameter ::
	CallArgumentError.CallArgumentError_NoneConstantParameter
CallArgumentError_OutOfOrderParameters ::
	CallArgumentError.CallArgumentError_OutOfOrderParameters
CallArgumentError_MAX :: CallArgumentError.CallArgumentError_MAX

CallArgumentErrorMode :: enum i32 {
	NoErrors,
	ShowErrors,
}

CallArgumentData :: struct {
	gen_entity:         ^Entity,
	score:              i64,
	result_type:        ^Type,
	bound_by_later_arg: bool,
}

PolyProcData :: struct {
	gen_entity:         ^Entity,
	proc_info:          ^ProcInfo,
	bound_by_later_arg: bool,
}

ValidIndexAndScore :: struct {
	index:              int,
	score:              i64,
	bound_by_later_arg: bool,
}

LoadDirectiveResult :: enum i32 {
	LoadDirective_Success  = 0,
	LoadDirective_Error    = 1,
	LoadDirective_NotFound = 2,
}

LoadDirective_Success :: LoadDirectiveResult.LoadDirective_Success
LoadDirective_Error :: LoadDirectiveResult.LoadDirective_Error
LoadDirective_NotFound :: LoadDirectiveResult.LoadDirective_NotFound

// NOTE(bill): A polymorphic procedure or record that instantiates itself with a new type each time never finishes
// 	`f :: proc(x: $T) { f([1]T{x}) }`.
// Instantiations within core, vendor, examples, and tests nest at most 9 deep.
MAX_POLYMORPHIC_INSTANTIATION_DEPTH :: 100

CIdentSuggestion :: struct {
	name: string,
	msg:  string,
}

UnpackFlag :: u32

UnpackFlag_None :: 0
UnpackFlag_AllowOk :: 1 << 0
UnpackFlag_AllowUndef :: 1 << 1
// For calls to polymorphic procedures: an argument that needs a target type (`{...}`, `.Member`)
// with no concrete type hint is left unchecked as a deferred operand instead of erroring, to be
// resolved once the poly parameter's type is known (see materialize_deferred_untyped_arg).
UnpackFlag_DeferUntypedArg :: 1 << 2

TypeAndToken :: struct {
	type:  ^Type,
	token: Token,
}

IndexedCompoundLitElem :: struct {
	index: i64,
	elem:  ^Ast,
}

ExprStringFlag :: u32

ExprString_Shorthand :: 1 << 0
ExprString_ShortLiterals :: 1 << 1

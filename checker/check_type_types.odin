package checker

// NOTE(bill: 2026-10-01)
//
// The substitution engine is the way a polymorphic parameter type is resolved or a `$T: Constraint` specialization is checked:
//     `subst_unify` matches a pattern against a source PURELY (no node/entity mutation), accumulating bindings
//     `subst_apply` reconstructs the instantiated type by CONSTRUCTION
//     `subst_bind_entities` binds the poly-scope entities
//     `subst_unify_constraint` handles specialization conformance
//
//
// The old in-place mutator (is_polymorphic_type_assignable / check_type_specialization_to)
// has been removed a pattern the engine cannot match is a definite non-match,
// surfaced as a call-site error rather than silently mishandled.
// The old mutator a lovely mess of `memmove` nonsense which was quite fragile,
// so changing it to this should make things a heck of a lot more stable in the long run.

SubstResult :: enum u8 {
	Subst_Unhandled,
	Subst_NoMatch,
	Subst_Matched,
}

Subst_Unhandled :: SubstResult.Subst_Unhandled
Subst_NoMatch :: SubstResult.Subst_NoMatch
Subst_Matched :: SubstResult.Subst_Matched

PolyBindKind :: enum u8 {
	PolyBind_Type,
	PolyBind_Value,
	PolyBind_EnumArray,
}

PolyBind_Type :: PolyBindKind.PolyBind_Type
PolyBind_Value :: PolyBindKind.PolyBind_Value
PolyBind_EnumArray :: PolyBindKind.PolyBind_EnumArray

PolyBinding :: struct {
	key:        ^Entity,
	kind:       PolyBindKind,
	type:       ^Type, // PolyBind_Type: bound type; PolyBind_EnumArray: source EnumeratedArray
	value:      ExactValue, // PolyBind_Value: the constant (array/matrix/simd count, or a record const param of any type)
	value_type: ^Type, // PolyBind_Value: entity type the binding gives the constant
}

PolySubst :: struct {
	items: [dynamic]PolyBinding,
}

// IMPORTANT NOTE(bill): This must match the definition in dynamic_map_internal.odin
MAP_CELL_CACHE_LINE_LOG2 :: 6
MAP_CELL_CACHE_LINE_SIZE :: 1 << MAP_CELL_CACHE_LINE_LOG2
#assert(MAP_CELL_CACHE_LINE_SIZE >= 64)

SoaTypeWorkerData :: struct {
	ctx:            CheckerContext,
	type:           ^Type,
	wait_to_finish: bool,
}

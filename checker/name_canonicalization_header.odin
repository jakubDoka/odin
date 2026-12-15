package checker

/*
	General Rules for canonical name mangling

	* No spaces between any values

	* normal declarations - pkg::name
	* builtin names - just their normal name e.g. `i32` or `string`
	* nested (zero level) - pkg::parent1::parent2::name
	* nested (more scopes) - pkg::parent1::parent2::name[4]
		* [4] indicates the 4th scope within a procedure numbered in depth-first order
	* file private - pkg::[file_name]::name
		* Example: `pkg::[file.odin]::Type`
	* polymorphic procedure/type - pkg::foo:TYPE
		* naming convention for parameters
			* type
			* $typeid_based_name
			* $$constant_parameter
		* Example: `foo::to_thing:proc(u64)->([]u8)`
	* nested decl in polymorphic procedure - pkg::foo:TYPE::name
	* anonymous procedures - pkg::foo::$anon[file.odin:123]
		* 123 is the file offset in bytes
*/

CANONICAL_TYPE_SEPARATOR :: ":"
CANONICAL_NAME_SEPARATOR :: "::"
// #define CANONICAL_NAME_SEPARATOR  "·"
CANONICAL_BIT_FIELD_SEPARATOR :: "|"
CANONICAL_PARAM_SEPARATOR :: ","
CANONICAL_PARAM_TYPEID :: "$"
CANONICAL_PARAM_CONST :: "$$"
CANONICAL_PARAM_C_VARARG :: "#c_vararg"
CANONICAL_PARAM_VARARG :: ".."
CANONICAL_FIELD_SEPARATOR :: ","
CANONICAL_ANON_PREFIX :: "$anon"
CANONICAL_NONE_TYPE :: "<>"
CANONICAL_RANGE_OPERATOR :: "..="

TypeSetIterator_operator_inc :: proc(
	self: ^TypeSetIterator,
) -> ^TypeSetIterator {
	for {
		self.index += 1
		if self.set.capacity == self.index {
			return self
		}
		key := self.set.keys[self.index]
		if key.hash != 0 && key.hash != TYPE_SET_TOMBSTONE {
			return self
		}
	}
}

TypeSetIterator_operator_eq :: proc(
	self: ^TypeSetIterator,
	other: TypeSetIterator,
) -> bool {
	return self.set == other.set && self.index == other.index
}

TypeSetIterator_operator_TypeInfoPair_ptr :: proc(
	self: TypeSetIterator,
) -> ^TypeInfoPair {
	return &self.set.keys[self.index]
}

map_get_canonical :: proc(h: ^PtrMap(u64, $V), key: ^Type) -> ^V {
	return map_get_ordered(h, type_hash_canonical_type(key))
}

map_set_canonical :: proc(h: ^PtrMap(u64, $V), key: ^Type, value: V) {
	map_set_ordered(h, type_hash_canonical_type(key), value)
}

map_must_get_canonical :: proc(h: ^PtrMap(u64, $V), key: ^Type) -> ^V {
	return map_must_get_ordered(h, type_hash_canonical_type(key))
}

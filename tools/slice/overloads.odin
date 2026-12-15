package checker_slice

frozen_name :: proc(path, name: string, line: int) -> string {
	// Match audited overloads by definition at the pin, not by proc-group order.
	Frozen_Overload :: struct {
		line:      int,
		cpp, odin: string,
	}
	@(static) types := [?]Frozen_Overload {
		{6345, "type_to_string", "type_to_string_Type_allocator"},
		{6348, "type_to_string", "type_to_string_Type"},
	}
	@(static) checker := [?]Frozen_Overload {
		{41, "check_rtti_type_disallowed", "check_rtti_type_disallowed_Token"},
		{53, "check_rtti_type_disallowed", "check_rtti_type_disallowed_Ast"},
		{602, "check_vet_flags", "check_vet_flags_CheckerContext"},
		{613, "check_vet_flags", "check_vet_flags_Ast"},
		{618, "check_feature_flags", "check_feature_flags_CheckerContext"},
		{634, "check_feature_flags", "check_feature_flags_Entity"},
		{2059, "type_info_index", "type_info_index_TypeInfoPair"},
		{2077, "type_info_index", "type_info_index_Type"},
		{2177, "add_semantic_ident", "add_semantic_ident_Token"},
		{2183, "add_semantic_ident", "add_semantic_ident_Ast"},
		{2273, "add_entity_with_name", "add_entity_with_name_CheckerContext"},
		{2294, "add_entity_with_name", "add_entity_with_name_CheckerInfo"},
		{2788, "check_procedure_later", "check_procedure_later_ProcInfo"},
		{2812, "check_procedure_later", "check_procedure_later_AstFile"},
	}
	@(static) check_expr := [?]Frozen_Overload {
		{238, "check_did_you_mean_type", "check_did_you_mean_type_Array"},
		{253, "check_did_you_mean_type", "check_did_you_mean_type_Slice"},
		{
			7475,
			"lookup_procedure_parameter",
			"lookup_procedure_parameter_TypeProc",
		},
		{7490, "lookup_procedure_parameter", "lookup_procedure_parameter_Type"},
		{11117, "add_to_seen_map", "add_to_seen_map_range"},
		{11146, "add_to_seen_map", "add_to_seen_map_operand"},
		{15526, "expr_to_string", "expr_to_string_Ast"},
		{15529, "expr_to_string", "expr_to_string_Ast_allocator"},
		{15532, "expr_to_string_exact", "expr_to_string_exact_Ast"},
		{15535, "expr_to_string_exact", "expr_to_string_exact_Ast_allocator"},
	}

	overloads: []Frozen_Overload
	switch path {
	case "src/types.cpp":
		overloads = types[:]
	case "src/checker.cpp":
		overloads = checker[:]
	case "src/check_expr.cpp":
		overloads = check_expr[:]
	}
	for entry in overloads {
		if entry.line == line && entry.cpp == name {
			return entry.odin
		}
	}
	return name
}

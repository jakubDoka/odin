package checker

alloc_tav_value :: proc(value: ^ExactValue) -> ^ExactValue {
	if value.kind == ExactValue_Invalid && value.variant_type == nil {
		return nil
	}
	v := permanent_alloc_item(ExactValue)
	v^ = value^
	return v
}

AstTypeAndValue_value :: proc(tav: ^AstTypeAndValue) -> ^ExactValue {
	if tav.value_ptr != nil {
		return tav.value_ptr
	}
	return &empty_exact_value
}

AstTypeAndValue_set_value :: proc(tav: ^AstTypeAndValue, value: ^ExactValue) {
	tav.value_ptr = alloc_tav_value(value)
}

default_calling_convention :: proc() -> ProcCallingConvention {
	if build_context.bedrock {
		// return ProcCC_Contextless;
	}
	return ProcCC_Odin
}

Ast_file :: proc(ast: ^Ast) -> ^AstFile {
	// NOTE(bill): This doesn't need to call get_ast_file_from_id which
	return global_files[ast.file_id]
}

Ast_thread_safe_file :: proc(ast: ^Ast) -> ^AstFile {
	return thread_safe_get_ast_file_from_id(ast.file_id)
}

is_ast_expr :: proc(node: ^Ast) -> bool {
	return node.kind > Ast__ExprBegin && node.kind < Ast__ExprEnd
}

is_ast_stmt :: proc(node: ^Ast) -> bool {
	return node.kind > Ast__StmtBegin && node.kind < Ast__StmtEnd
}

is_ast_complex_stmt :: proc(node: ^Ast) -> bool {
	return node.kind > Ast__ComplexStmtBegin && node.kind < Ast__ComplexStmtEnd
}

is_ast_decl :: proc(node: ^Ast) -> bool {
	return node.kind > Ast__DeclBegin && node.kind < Ast__DeclEnd
}

is_ast_type :: proc(node: ^Ast) -> bool {
	return node.kind > Ast__TypeBegin && node.kind < Ast__TypeEnd
}

is_ast_when_stmt :: proc(node: ^Ast) -> bool {
	return node.kind == Ast_WhenStmt
}

ast_allocator :: proc(f: ^AstFile) -> Allocator {
	return permanent_allocator()
}

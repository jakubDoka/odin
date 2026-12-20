package checker

import "core:fmt"
import "core:strings"
import "core:sync"

is_diverging_expr :: proc(expr: ^Ast) -> bool {
	expr := unparen_expr(expr)
	if expr.kind != .Ast_CallExpr {
		return false
	}
	if expr.CallExpr.proc_.kind == .Ast_BasicDirective {
		name := expr.CallExpr.proc_.BasicDirective.name.string
		return name == "panic"
	}
	proc_ := unparen_expr(expr.CallExpr.proc_)
	tv := type_and_value_of_expr(proc_)
	if tv.mode == .Addressing_Builtin {
		e := entity_of_node(proc_)
		id := BuiltinProcId.BuiltinProc_Invalid
		if e != nil {
			id = BuiltinProcId(e.Builtin.id)
		} else {
			id = .BuiltinProc_DIRECTIVE
		}
		return builtin_procs[id].diverging
	}
	t := base_type(tv.type)
	return t != nil && t.kind == .Type_Proc && t.Proc.diverging
}
is_diverging_stmt :: proc(stmt: ^Ast) -> bool {
	if stmt.kind != .Ast_ExprStmt {
		return false
	}
	return is_diverging_expr(stmt.ExprStmt.expr)
}
contains_deferred_call :: proc(node: ^Ast) -> bool {
	if sync.atomic_load(&node.viral_state_flags) &
		   ViralStateFlag_ContainsDeferredProcedure !=
	   0 {
		return true
	}
	#partial switch node.kind {
	case .Ast_ExprStmt:
		return contains_deferred_call(node.ExprStmt.expr)
	case .Ast_AssignStmt:
		for i in 0 ..< len(node.AssignStmt.rhs) {
			if contains_deferred_call(node.AssignStmt.rhs[i]) {
				return true
			}
		}
		for i in 0 ..< len(node.AssignStmt.lhs) {
			if contains_deferred_call(node.AssignStmt.lhs[i]) {
				return true
			}
		}
	case .Ast_ValueDecl:
		for i in 0 ..< len(node.ValueDecl.values) {
			if contains_deferred_call(node.ValueDecl.values[i]) {
				return true
			}
		}
	}
	return false
}
check_stmt_list :: proc(ctx: ^CheckerContext, stmts: []^Ast, flags: u32) {
	flags := flags
	if len(stmts) == 0 {
		return
	}
	if flags & Stmt_CheckScopeDecls != 0 {
		check_scope_decls(ctx, stmts, int(1.2 * f64(len(stmts))))
	}
	ft_ok := flags & Stmt_FallthroughAllowed != 0
	flags &~= Stmt_FallthroughAllowed
	max := len(stmts)
	for i := len(stmts) - 1; i >= 0; i -= 1 {
		if stmts[i].kind != .Ast_EmptyStmt {
			break
		}
		max -= 1
	}
	max_non_constant_declaration := len(stmts)
	for i := len(stmts) - 1; i >= 0; i -= 1 {
		if stmts[i].kind == .Ast_EmptyStmt {
			// Okay
		} else if stmts[i].kind == .Ast_ValueDecl &&
		   !stmts[i].ValueDecl.is_mutable {
			// Okay
		} else {
			break
		}
		max_non_constant_declaration -= 1
	}
	for i := 0; i < max; i += 1 {
		n := stmts[i]
		if n.kind == .Ast_EmptyStmt {
			continue
		}
		new_flags := flags
		if ft_ok && i + 1 == max {
			new_flags |= Stmt_FallthroughAllowed
		}
		prev_stmt_flags := ctx.stmt_flags
		ctx.stmt_flags = new_flags
		check_stmt(ctx, n, new_flags)
		ctx.stmt_flags = prev_stmt_flags
		if i + 1 < max_non_constant_declaration {
			#partial switch n.kind {
			case .Ast_ReturnStmt:
				error(n, "Statements after this 'return' are never executed")
			case .Ast_BranchStmt:
				error(
					n,
					"Statements after this '%s' are never executed",
					n.BranchStmt.token.string,
				)
			case .Ast_ExprStmt:
				if is_diverging_stmt(n) {
					error(
						n,
						"Statements after a diverging procedure call are never executed",
					)
				}
			}
		} else if i + 1 == max_non_constant_declaration {
			if is_diverging_stmt(n) {
				for j := 0; j < i; j += 1 {
					stmt := stmts[j]
					if stmt.kind == .Ast_ValueDecl && !stmt.ValueDecl.is_mutable {
					} else if stmt.kind == .Ast_DeferStmt {
						error(
							stmt,
							"Unreachable defer statement due to diverging procedure call at the end of the current scope",
						)
					} else if contains_deferred_call(stmt) {
						error(
							stmt,
							"Unreachable deferred procedure call due to a diverging procedure call at the end of the current scope",
						)
					}
				}
			}
		}
	}
}
check_is_terminating_list :: proc(stmts: []^Ast, label: string) -> bool {
	// Iterate backwards
	for n := len(stmts) - 1; n >= 0; n -= 1 {
		stmt := stmts[n]
		if stmt.kind == .Ast_EmptyStmt {
			// Okay
		} else if stmt.kind == .Ast_ValueDecl && !stmt.ValueDecl.is_mutable {
			// Okay
		} else if is_diverging_stmt(stmt) {
			return true
		} else {
			return check_is_terminating(stmt, label)
		}
	}
	return false
}
check_has_break_list :: proc(
	stmts: []^Ast,
	label: string,
	implicit: bool,
) -> bool {
	for stmt in stmts {
		if check_has_break(stmt, label, implicit) {
			return true
		}
	}
	return false
}
check_has_break_expr :: proc(expr: ^Ast, label: string) -> bool {
	if expr != nil &&
	   sync.atomic_load(&expr.viral_state_flags) &
			   ViralStateFlag_ContainsOrBreak !=
		   0 {
		return true
	}
	return false
}
check_has_break_expr_list :: proc(exprs: []^Ast, label: string) -> bool {
	for expr in exprs {
		if check_has_break_expr(expr, label) {
			return true
		}
	}
	return false
}
check_has_break :: proc(stmt: ^Ast, label: string, implicit: bool) -> bool {
	#partial switch stmt.kind {
	case .Ast_BranchStmt:
		if stmt.BranchStmt.token.kind == .Token_break {
			if stmt.BranchStmt.label == nil {
				return implicit
			}
			if stmt.BranchStmt.label.kind == .Ast_Ident &&
			   stmt.BranchStmt.label.Ident.token.string == label {
				return true
			}
		}
	case .Ast_DeferStmt:
		return check_has_break(stmt.DeferStmt.stmt, label, implicit)
	case .Ast_BlockStmt:
		return check_has_break_list(stmt.BlockStmt.stmts, label, implicit)
	case .Ast_IfStmt:
		if stmt.IfStmt.init != nil &&
		   check_has_break(stmt.IfStmt.init, label, implicit) {
			return true
		}
		if stmt.IfStmt.cond != nil &&
		   check_has_break_expr(stmt.IfStmt.cond, label) {
			return true
		}
		if check_has_break(stmt.IfStmt.body, label, implicit) ||
		   (stmt.IfStmt.else_stmt != nil &&
				   check_has_break(stmt.IfStmt.else_stmt, label, implicit)) {
			return true
		}
	case .Ast_CaseClause:
		return check_has_break_list(stmt.CaseClause.stmts, label, implicit)
	case .Ast_SwitchStmt:
		if stmt.SwitchStmt.init != nil &&
		   check_has_break_expr(stmt.SwitchStmt.init, label) {
			return true
		}
		if label != "" && check_has_break(stmt.SwitchStmt.body, label, false) {
			return true
		}
	case .Ast_TypeSwitchStmt:
		if label != "" && check_has_break(stmt.TypeSwitchStmt.body, label, false) {
			return true
		}
	case .Ast_ForStmt:
		if stmt.ForStmt.init != nil &&
		   check_has_break(stmt.ForStmt.init, label, implicit) {
			return true
		}
		if stmt.ForStmt.cond != nil &&
		   check_has_break_expr(stmt.ForStmt.cond, label) {
			return true
		}
		if stmt.ForStmt.post != nil &&
		   check_has_break(stmt.ForStmt.post, label, implicit) {
			return true
		}
		if label != "" && check_has_break(stmt.ForStmt.body, label, false) {
			return true
		}
	case .Ast_RangeStmt:
		if label != "" && check_has_break(stmt.RangeStmt.body, label, false) {
			return true
		}
	case .Ast_ExprStmt:
		if sync.atomic_load(&stmt.ExprStmt.expr.viral_state_flags) &
			   ViralStateFlag_ContainsOrBreak !=
		   0 {
			return true
		}
	case .Ast_ValueDecl:
		if stmt.ValueDecl.is_mutable &&
		   check_has_break_expr_list(stmt.ValueDecl.values, label) {
			return true
		}
	case .Ast_AssignStmt:
		if check_has_break_expr_list(stmt.AssignStmt.lhs, label) {
			return true
		}
		if check_has_break_expr_list(stmt.AssignStmt.rhs, label) {
			return true
		}
	}
	return false
}
label_string :: proc(node: ^Ast) -> string {
	assert(node != nil)
	if node.kind == .Ast_Ident {
		return node.Ident.token.string
	} else if node.kind == .Ast_Label {
		return label_string(node.Label.name)
	}
	assert("INVALID LABEL" != "")
	return {}
}

// NOTE(bill): The last expression has to be a 'return' statement
// TODO(bill): This is a mild hack and should be probably handled properly
check_is_terminating :: proc(node: ^Ast, label: string) -> bool {
	#partial switch node.kind {
	case .Ast_ReturnStmt:
		return true
	case .Ast_BlockStmt:
		bs := &node.BlockStmt
		if check_is_terminating_list(bs.stmts[:], label) {
			if bs.label != nil {
				return check_is_terminating_list(bs.stmts[:], label_string(bs.label))
			}
			return true
		}
	case .Ast_ExprStmt:
		es := &node.ExprStmt
		return check_is_terminating(unparen_expr(es.expr), label)
	case .Ast_ValueDecl:
		vd := &node.ValueDecl
		return check_has_break_expr_list(vd.values[:], label)
	case .Ast_AssignStmt:
		as := &node.AssignStmt
		return(
			check_has_break_expr_list(as.lhs[:], label) ||
			check_has_break_expr_list(as.rhs[:], label) \
		)
	case .Ast_BranchStmt:
		bs := &node.BranchStmt
		return bs.token.kind == .Token_fallthrough
	case .Ast_IfStmt:
		is := &node.IfStmt
		if is.else_stmt != nil {
			if check_is_terminating(is.body, label) &&
			   check_is_terminating(is.else_stmt, label) {
				return true
			}
		}
	case .Ast_WhenStmt:
		ws := &node.WhenStmt
		// TODO(bill): Is this logic correct for when statements?
		tv := &ws.cond.tav
		if tv.mode != .Addressing_Constant {
			// NOTE(bill): Check the things regardless as a bug occurred earlier
			if ws.else_stmt != nil {
				if check_is_terminating(ws.body, label) &&
				   check_is_terminating(ws.else_stmt, label) {
					return true
				}
			}
			return false
		}
		if AstTypeAndValue_value(tv).kind == .ExactValue_Bool {
			if AstTypeAndValue_value(tv).value_bool {
				return check_is_terminating(ws.body, label)
			} else {
				if ws.else_stmt == nil {
					return false
				}
				return check_is_terminating(ws.else_stmt, label)
			}
		}
	case .Ast_ForStmt:
		fs := &node.ForStmt
		if fs.cond == nil && !check_has_break(fs.body, label, true) {
			if fs.label != nil {
				return !check_has_break(fs.body, label_string(fs.label), false)
			}
			return true
		}
	case .Ast_UnrollRangeStmt:
		return false
	case .Ast_RangeStmt:
		return false
	case .Ast_SwitchStmt:
		ss := &node.SwitchStmt
		has_default := false
		for i in 0 ..< len(ss.body.BlockStmt.stmts) {
			clause := ss.body.BlockStmt.stmts[i]
			fmt.assertf(
				clause.kind == .Ast_CaseClause,
				"expected '%s' got '%s'",
				ast_strings[Ast_CaseClause],
				ast_strings[clause.kind],
			)
			cc := &clause.CaseClause
			if len(cc.list) == 0 {
				has_default = true
			}
			if !check_is_terminating_list(cc.stmts[:], label) ||
			   check_has_break_list(cc.stmts[:], label, true) {
				return false
			}
		}
		return has_default
	case .Ast_TypeSwitchStmt:
		ss := &node.TypeSwitchStmt
		has_default := false
		for i in 0 ..< len(ss.body.BlockStmt.stmts) {
			clause := ss.body.BlockStmt.stmts[i]
			fmt.assertf(
				clause.kind == .Ast_CaseClause,
				"expected '%s' got '%s'",
				ast_strings[Ast_CaseClause],
				ast_strings[clause.kind],
			)
			cc := &clause.CaseClause
			if len(cc.list) == 0 {
				has_default = true
			}
			if !check_is_terminating_list(cc.stmts[:], label) ||
			   check_has_break_list(cc.stmts[:], label, true) {
				return false
			}
		}
		return has_default
	}
	return false
}

check_assignment_variable :: proc(
	ctx: ^CheckerContext,
	lhs, rhs: ^Operand,
	context_name: string,
) -> ^Type {
	if rhs.mode == .Addressing_Invalid {
		return nil
	}
	if rhs.type == t_invalid &&
	   rhs.mode != .Addressing_ProcGroup &&
	   rhs.mode != .Addressing_Builtin {
		return nil
	}
	node := unparen_expr(lhs.expr)
	// NOTE(bill): Ignore assignments to '_'
	if is_blank_ident(node) {
		context_name := "assignment to '_' identifier"
		check_assignment(ctx, rhs, nil, context_name)
		#partial switch rhs.mode {
		case .Addressing_ProcGroup:
			expr_str := expr_to_string(rhs.expr)
			defer gb_string_free(expr_str)
			error(
				rhs.expr,
				"Cannot assign procedure group '%s' in %s",
				strings.to_string(expr_str),
				context_name,
			)
			rhs.mode = .Addressing_Invalid
			return nil
		case .Addressing_Builtin:
			// a builtin is not a value
			expr_str := expr_to_string(rhs.expr)
			defer gb_string_free(expr_str)
			error(
				rhs.expr,
				"Cannot assign built-in procedure '%s' in %s",
				strings.to_string(expr_str),
				context_name,
			)
			rhs.mode = .Addressing_Invalid
			return nil
		case .Addressing_Invalid:
			return nil
		case:
			return rhs.type
		}
	}
	e: ^Entity
	used := false
	if lhs.mode == .Addressing_Invalid ||
	   (lhs.type == t_invalid &&
			   lhs.mode != .Addressing_ProcGroup &&
			   lhs.mode != .Addressing_Builtin) {
		return nil
	}
	if rhs.mode == .Addressing_ProcGroup {
		procs := proc_group_entities(ctx, rhs^)
		assert(len(procs) > 0)
		// NOTE(bill): These should be done
		for i in 0 ..< len(procs) {
			t := base_type(procs[i].type)
			if t == t_invalid {
				continue
			}
			x: Operand
			x.mode = .Addressing_Value
			x.type = t
			if check_is_assignable_to(ctx, &x, lhs.type) {
				e = procs[i]
				add_entity_use(ctx, rhs.expr, e)
				break
			}
		}
		if e != nil {
			rhs.mode = .Addressing_Value
			rhs.type = e.type
			rhs.proc_group = nil
		}
	} else {
		ident_node: ^Ast
		if node.kind == .Ast_Ident {
			ident_node = node
		} else if node.kind == .Ast_IndexExpr &&
		   node.IndexExpr.expr.kind == .Ast_Ident {
			ident_node = node.IndexExpr.expr
		}
		if ident_node != nil {
			fmt.assertf(
				ident_node.kind == .Ast_Ident,
				"expected '%s' got '%s'",
				ast_strings[Ast_Ident],
				ast_strings[ident_node.kind],
			)
			i := &ident_node.Ident
			e = scope_lookup(ctx.scope, i.interned, i.hash)
			if e != nil && e.kind == .Entity_Variable {
				used = (sync.atomic_load(&e.flags) & EntityFlag_Used) != 0 // NOTE(bill): Make backup just in case
			}
		}
	}
	if e != nil && used {
		sync.atomic_or(&e.flags, EntityFlag_Used)}
	assignment_type := lhs.type
	if rhs.mode == .Addressing_Type && is_type_polymorphic(rhs.type) {
		t := type_to_string(rhs.type)
		error(
			rhs.expr,
			"Invalid use of a non-specialized polymorphic type '%s'",
			strings.to_string(t),
		)
		gb_string_free(t)
	}
	#partial switch lhs.mode {
	case .Addressing_Invalid:
		return nil
	case .Addressing_Variable:
		if e != nil && e.kind == .Entity_Variable && e.Variable.is_rodata {
			error(
				lhs.expr,
				"Assignment to variable '%s' marked as @(rodata) is not allowed",
				e.token.string,
			)
		}
	case .Addressing_MapIndex:
		ln := unparen_expr(lhs.expr)
		if ln.kind == .Ast_IndexExpr {
			x := ln.IndexExpr.expr
			tav := type_and_value_of_expr(x)
			assert(tav.mode != .Addressing_Invalid)
			if tav.mode != .Addressing_Variable {
				if !is_type_pointer(tav.type) {
					str := expr_to_string(lhs.expr)
					error(
						lhs.expr,
						"Cannot assign to the value of a map '%s'",
						strings.to_string(str),
					)
					gb_string_free(str)
					return nil
				}
			}
		}
	case .Addressing_Context:
	case .Addressing_SoaVariable:
	case .Addressing_SwizzleVariable:
	case:
		if lhs.expr.kind == .Ast_SelectorExpr {
			// NOTE(bill): Extra error checks
			op_c := Operand {
				mode = .Addressing_Invalid,
			}
			fmt.assertf(
				lhs.expr.kind == .Ast_SelectorExpr,
				"expected '%s' got '%s'",
				ast_strings[Ast_SelectorExpr],
				ast_strings[lhs.expr.kind],
			)
			se := &lhs.expr.SelectorExpr
			check_expr(ctx, &op_c, se.expr)
			if op_c.mode == .Addressing_MapIndex {
				str := expr_to_string(lhs.expr)
				error(
					lhs.expr,
					"Cannot assign to struct field '%s' in map",
					strings.to_string(str),
				)
				gb_string_free(str)
				return nil
			}
		}
		e := entity_of_node(lhs.expr)
		original_e := e
		name := unparen_expr(lhs.expr)
		for name.kind == .Ast_SelectorExpr {
			name = name.SelectorExpr.expr
			e = entity_of_node(name)
		}
		if e == nil {
			e = original_e
		}
		str := expr_to_string(lhs.expr)
		if e != nil && (sync.atomic_load(&e.flags) & EntityFlag_Param) != 0 {
			begin_error_block()
			defer end_error_block()
			if (sync.atomic_load(&e.flags) & EntityFlag_Using) != 0 {
				error(
					lhs.expr,
					"Cannot assign to '%s' which is from a 'using' procedure parameter",
					strings.to_string(str),
				)
			} else {
				error(
					lhs.expr,
					"Cannot assign to '%s' which is a procedure parameter",
					strings.to_string(str),
				)
			}
			if is_type_pointer(e.type) {
				error_line(
					"\tSuggestion: Did you mean to shadow it? '%s := %s'?\n",
					e.token.string,
					e.token.string,
				)
			} else {
				error_line(
					"\tSuggestion: Did you mean to pass '%s' by pointer?\n",
					e.token.string,
				)
			}
			show_error_on_line(e.token.pos, token_pos_end(&e.token))
		} else {
			begin_error_block()
			defer end_error_block()
			error(lhs.expr, "Cannot assign to '%s'", strings.to_string(str))
			if e != nil && (sync.atomic_load(&e.flags) & EntityFlag_ForValue) != 0 {
				offset := show_error_on_line(e.token.pos, token_pos_end(&e.token))
				if offset < 0 {
					if is_type_map(e.type) {
						error_line(
							"\tSuggestion: Did you mean? 'for key, &%s in ...'\n",
							e.token.string,
						)
					} else {
						error_line(
							"\tSuggestion: Did you mean? 'for &%s in ...'\n",
							e.token.string,
						)
					}
				} else {
					error_line("\t")
					for i := 0; i < offset - 1; i += 1 {
						error_line(" ")
					}
					error_line(
						"'%s' is immutable, declare it as '&%s' to make it mutable\n",
						e.token.string,
						e.token.string,
					)
				}
			} else if e != nil && (sync.atomic_load(&e.flags) & EntityFlag_SwitchValue) != 0 {
				offset := show_error_on_line(e.token.pos, token_pos_end(&e.token))
				if offset < 0 {
					error_line(
						"\tSuggestion: Did you mean? 'switch &%s in ...'\n",
						e.token.string,
					)
				} else {
					error_line("\t")
					for i := 0; i < offset - 1; i += 1 {
						error_line(" ")
					}
					error_line(
						"'%s' is immutable, declare it as '&%s' to make it mutable\n",
						e.token.string,
						e.token.string,
					)
				}
			}
		}
		gb_string_free(str)
	}
	lhs_e := entity_of_node(lhs.expr)
	prev_bit_field_bit_size := ctx.bit_field_bit_size
	if lhs_e != nil &&
	   lhs_e.kind == .Entity_Variable &&
	   lhs_e.Variable.bit_field_bit_size != 0 {
		// HACK NOTE(bill): This is a bit of a hack, but it will work fine for this use case
		ctx.bit_field_bit_size = lhs_e.Variable.bit_field_bit_size
	}
	check_assignment(ctx, rhs, assignment_type, context_name)
	ctx.bit_field_bit_size = prev_bit_field_bit_size
	if rhs.mode == .Addressing_Invalid {
		return nil
	}
	return rhs.type
}
check_stmt :: proc(ctx: ^CheckerContext, node: ^Ast, flags: u32) {
	prev_state_flags := ctx.state_flags
	if node.state_flags != 0 {
		in_ := node.state_flags
		out := ctx.state_flags
		if (in_ & StateFlag_no_bounds_check) != 0 {
			out |= StateFlag_no_bounds_check
			out &~= StateFlag_bounds_check
		} else if (in_ & StateFlag_bounds_check) != 0 {
			out |= StateFlag_bounds_check
			out &~= StateFlag_no_bounds_check
		}
		if (in_ & StateFlag_no_type_assert) != 0 {
			out |= StateFlag_no_type_assert
			out &~= StateFlag_type_assert
		} else if (in_ & StateFlag_type_assert) != 0 {
			out |= StateFlag_type_assert
			out &~= StateFlag_no_type_assert
		}
		ctx.state_flags = out
	}
	check_stmt_internal(ctx, node, flags)
	ctx.state_flags = prev_state_flags
}
check_when_stmt :: proc(ctx: ^CheckerContext, ws: ^AstWhenStmt, flags: u32) {
	operand := Operand {
		mode = Addressing_Invalid,
	}
	check_expr(ctx, &operand, ws.cond)
	if operand.mode != Addressing_Constant || !is_type_boolean(operand.type) {
		error(ws.cond, "Non-constant boolean 'when' condition")
		return
	}
	if ws.body == nil || ws.body.kind != Ast_BlockStmt {
		error(ws.cond, "Invalid body for 'when' statement")
		return
	}
	taken := operand.value.kind == ExactValue_Bool && operand.value.value_bool
	if build_context.export_semantics_format != SemanticsFormat_Invalid {
		per_thread_array_add(
			&ctx.info.semantic_when_queue,
			SemanticWhen{ws, taken},
		)
	}
	if taken {
		check_stmt_list(ctx, ws.body.BlockStmt.stmts[:], flags)
	} else if ws.else_stmt != nil {
		#partial switch ws.else_stmt.kind {
		case Ast_BlockStmt:
			check_stmt_list(ctx, ws.else_stmt.BlockStmt.stmts[:], flags)
		case Ast_WhenStmt:
			check_when_stmt(ctx, &ws.else_stmt.WhenStmt, flags)
		case:
			error(ws.else_stmt, "Invalid 'else' statement in 'when' statement")
		}
	}
}
check_label :: proc(ctx: ^CheckerContext, label, parent: ^Ast) {
	if label == nil {return}
	assert(label.kind == Ast_Label)
	l := &label.Label
	if l.name.kind != Ast_Ident {
		error(l.name, "A label's name must be an identifier")
		return
	}
	name := l.name.Ident.token.string
	if is_blank_ident(name) {
		error(l.name, "A label's name cannot be a blank identifier")
		return
	}
	if ctx.curr_proc_decl == nil {
		error(l.name, "A label is only allowed within a procedure")
		return
	}
	assert(ctx.decl != nil)
	ok := true
	for i := 0; i < len(ctx.decl.proc_.labels); i += 1 {
		bl := ctx.decl.proc_.labels[i]
		if bl.name == name {
			error(label, "Duplicate label with the name '%s'", name)
			ok = false
			break
		}
	}
	e := alloc_entity_label(
		ctx.scope,
		l.name.Ident.token,
		t_invalid,
		label,
		parent,
	)
	add_entity(ctx, ctx.scope, l.name, e)
	sync.atomic_store(&e.parent_proc_decl, ctx.curr_proc_decl)
	if ok {
		bl := BlockLabel{name, label}
		append(&ctx.decl.proc_.labels, bl)
	}
}

// Returns 'true' for 'continue', 'false' for 'return'
check_using_stmt_entity :: proc(
	ctx: ^CheckerContext,
	us: ^AstUsingStmt,
	expr: ^Ast,
	is_selector: bool,
	e: ^Entity,
) -> bool {
	if e == nil {
		if is_blank_ident(expr) {
			error(
				us.token,
				"'using' in a statement is not allowed with the blank identifier '_'",
			)
		} else {
			error(us.token, "'using' applied to an unknown entity")
		}
		return true
	}
	add_entity_use(ctx, expr, e)
	begin_error_block()
	defer end_error_block()
	#partial switch e.kind {
	case Entity_TypeName:
		t := base_type(e.type)
		if t.kind == Type_Enum {
			for i := 0; i < len(t.Enum.fields); i += 1 {
				f := t.Enum.fields[i]
				if !is_entity_exported(f) {continue}
				found := scope_insert(ctx.scope, f)
				if found != nil {
					expr_str := expr_to_string(expr)
					error(
						us.token,
						"Namespace collision while 'using' enum '%s' of: %s",
						strings.to_string(expr_str),
						found.token.string,
					)
					gb_string_free(expr_str)
					return false
				}
				f.using_parent = e
			}
		} else {
			error(us.token, "'using' can be only applied to enum type entities")
		}
	case Entity_ImportName:
		scope := e.ImportName.scope
		rw_mutex_lock(&scope.mutex)
		defer rw_mutex_unlock(&scope.mutex)
		for i: u32 = 0; i < scope.elements.cap; i += 1 {
			if scope.elements.slots[i].hash == 0 {continue}
			decl := scope.elements.slots[i].value
			if !is_entity_exported(decl, true) {continue}
			hash := scope.elements.slots[i].hash
			interned := scope.elements.keys[i]
			found := scope_insert_with_name(ctx.scope, interned, hash, decl)
			if found != nil {
				expr_str := expr_to_string(expr)
				error(
					us.token,
					"Namespace collision while 'using' import name '%s' of: %s\n\tat %s\n\tat %s",
					strings.to_string(expr_str),
					found.token.string,
					token_pos_to_string(found.token.pos),
					token_pos_to_string(decl.token.pos),
				)
				gb_string_free(expr_str)
				return false
			}
		}
	case Entity_Variable:
		is_ptr := is_type_pointer(e.type) || is_type_soa_pointer(e.type)
		t := base_type(type_deref(e.type))
		if t.kind == Type_Struct {
			wait_for_record_signal(
				&t.Struct.fields_wait_signal,
				&t.Struct.checking_thread,
			)
			found := t.Struct.scope
			assert(found != nil)
			slots := found.elements.slots
			cap := found.elements.cap
			for i: u32 = 0; i < cap; i += 1 {
				if slots[i].hash == 0 {continue}
				f := slots[i].value
				if f.kind == Entity_Variable {
					uvar := alloc_entity_using_variable(e, f.token, f.type, expr)
					if !is_ptr &&
					   (sync.atomic_load(&e.flags) & EntityFlag_Value) !=
						   0 {sync.atomic_or(&uvar.flags, EntityFlag_Value)}
					if (sync.atomic_load(&e.flags) & EntityFlag_Param) !=
					   0 {sync.atomic_or(&uvar.flags, EntityFlag_Param)}
					if (sync.atomic_load(&e.flags) & EntityFlag_SoaPtrField) !=
					   0 {sync.atomic_or(&uvar.flags, EntityFlag_SoaPtrField)}
					prev := scope_insert(ctx.scope, uvar)
					if prev != nil {
						expr_str := expr_to_string(expr)
						error(
							us.token,
							"Namespace collision while using '%s' of: '%s'",
							strings.to_string(expr_str),
							prev.token.string,
						)
						gb_string_free(expr_str)
						return false
					}
				}
			}
		} else {
			error(
				us.token,
				"'using' can only be applied to variables of type 'struct'",
			)
			return false
		}
	case Entity_Constant:
		error(us.token, "'using' cannot be applied to a constant")
	case Entity_Procedure, Entity_ProcGroup, Entity_Builtin:
		error(us.token, "'using' cannot be applied to a procedure")
	case Entity_Nil:
		error(us.token, "'using' cannot be applied to 'nil'")
	case Entity_Label:
		error(us.token, "'using' cannot be applied to a label")
	case Entity_Invalid:
		error(us.token, "'using' cannot be applied to an invalid entity")
	case:
		panic("TODO(bill): 'using' other expressions?")
	}
	return true
}
error_var_decl_identifier :: proc(name: ^Ast) {
	assert(name != nil)
	assert(name.kind != Ast_Ident)
	begin_error_block()
	defer end_error_block()
	s := expr_to_string(name)
	defer gb_string_free(s)
	error(
		name,
		"A variable declaration must be an identifier, got '%s'",
		strings.to_string(s),
	)
	if name.kind == Ast_Implicit {
		imp := name.Implicit.string
		if imp == "context" {
			error_line(
				"\tSuggestion: '%s' is a reserved keyword, would 'ctx' suffice?\n",
				imp,
			)
		} else {
			error_line("\tNote: '%s' is a reserved keyword\n", imp)
		}
	}
}
check_unroll_range_stmt :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	mod_flags: u32,
) {
	irs := &node.UnrollRangeStmt
	if node.kind != Ast_UnrollRangeStmt {
		fmt.panicf(
			"expected '%s' got '%s'",
			ast_strings[Ast_UnrollRangeStmt],
			ast_strings[node.kind],
		)
	}
	check_open_scope(ctx, node)
	defer check_close_scope(ctx)

	val0, val1: ^Type
	entities: [2]^Entity
	entity_count := 0

	unroll_count: i64 = -1

	if len(irs.args) > 0 {
		if len(irs.args) > 1 {
			error(
				irs.args[1],
				"#unroll only supports a single argument for the unroll per loop amount",
			)
		}
		arg := irs.args[0]
		if arg.kind == Ast_FieldValue {
			error(arg, "#unroll does not yet support named arguments")
			arg = arg.FieldValue.value
		}

		x: Operand
		check_expr(ctx, &x, arg)
		if x.mode != Addressing_Constant || !is_type_integer(x.type) {
			s := expr_to_string(x.expr)
			error(
				x.expr,
				"Expected a constant integer for #unroll, got '%s'",
				strings.to_string(s),
			)
			gb_string_free(s)
		} else {
			convert_to_typed(ctx, &x, t_int)
			if x.mode != Addressing_Invalid {
				value := exact_value_to_integer(x.value)
				v := exact_value_to_i64(value)
				if v < 1 {
					error(
						x.expr,
						"Expected a constant integer >= 1 for #unroll, got %d",
						v,
					)
				} else {
					unroll_count = v
					if v > 1024 {
						error(
							x.expr,
							"Too large of a value for #unroll, got %d, expected <= 1024",
							v,
						)
					}
				}
			}

		}
	}

	expr := unparen_expr(irs.expr)

	inline_for_depth := exact_value_i64(0)

	skip_expr: {
		if is_ast_range(expr) {
			ie := &expr.BinaryExpr
			if expr.kind != Ast_BinaryExpr {
				fmt.panicf(
					"expected '%s' got '%s'",
					ast_strings[Ast_BinaryExpr],
					ast_strings[expr.kind],
				)
			}
			x, y: Operand

			ok := check_range(ctx, expr, true, &x, &y, &inline_for_depth)
			if !ok {
				break skip_expr
			}

			val0 = x.type
			val1 = t_int
		} else {
			operand := Operand {
				mode = Addressing_Invalid,
			}
			check_expr_or_type(ctx, &operand, irs.expr, nil)

			if operand.mode == Addressing_Type {
				if !is_type_enum(operand.type) {
					t := type_to_string(operand.type)
					error(
						operand.expr,
						"Cannot iterate over the type '%s'",
						strings.to_string(t),
					)
					gb_string_free(t)
					break skip_expr
				} else {
					val0 = operand.type
					val1 = t_int
					add_type_info_type(ctx, operand.type)

					bt := base_type(operand.type)
					inline_for_depth = exact_value_i64(i64(len(bt.Enum.fields)))
					break skip_expr
				}
			} else if operand.mode != Addressing_Invalid {
				t := base_type(operand.type)
				#partial switch t.kind {
				case Type_Basic:
					if is_type_string16(t) && t.Basic.kind != Basic_cstring {
						val0 = t_rune
						val1 = t_int
						inline_for_depth = exact_value_i64(
							i64(len(operand.value.value_string)),
						)
						if unroll_count > 0 {
							error(node, "#unroll(%d) does not support strings", unroll_count)
						}
					} else if is_type_string(t) && t.Basic.kind != Basic_cstring {
						val0 = t_rune
						val1 = t_int
						inline_for_depth = exact_value_i64(
							i64(len(operand.value.value_string)),
						)
						if unroll_count > 0 {
							error(node, "#unroll(%d) does not support strings", unroll_count)
						}
					}
				case Type_Array:
					val0 = t.Array.elem
					val1 = t_int
					inline_for_depth =
						unroll_count > 0 ? exact_value_i64(unroll_count) : exact_value_i64(t.Array.count)
				case Type_EnumeratedArray:
					val0 = t.EnumeratedArray.elem
					val1 = t.EnumeratedArray.index
					if unroll_count > 0 {
						error(
							node,
							"#unroll(%d) does not support enumerated arrays",
							unroll_count,
						)
					}
					inline_for_depth = exact_value_i64(t.EnumeratedArray.count)

				case Type_Slice:
					if unroll_count > 0 {
						val0 = t.Slice.elem
						val1 = t_int
						inline_for_depth = exact_value_i64(unroll_count)
					}
				case Type_DynamicArray:
					if unroll_count > 0 {
						val0 = t.DynamicArray.elem
						val1 = t_int
						inline_for_depth = exact_value_i64(unroll_count)
					}
				case Type_FixedCapacityDynamicArray:
					if unroll_count > 0 {
						val0 = t.FixedCapacityDynamicArray.elem
						val1 = t_int
						inline_for_depth = exact_value_i64(unroll_count)
					}
				}
			}

			if val0 == nil {
				begin_error_block()
				defer end_error_block()
				s := expr_to_string(operand.expr)
				t := type_to_string(operand.type)
				defer gb_string_free(s)
				defer gb_string_free(t)
				error(
					operand.expr,
					"Cannot iterate over '%s' of type '%s' in an '#unroll for' statement",
					strings.to_string(s),
					strings.to_string(t),
				)

				if is_type_slice(operand.type) ||
				   is_type_dynamic_array(operand.type) ||
				   is_type_fixed_capacity_dynamic_array(operand.type) {
					error_line(
						"\tSuggestion: An unroll count `#unroll(N)` must be specified with an array of a runtime-known length\n",
					)
				}

			} else if operand.mode != Addressing_Constant &&
			   (unroll_count <= 0 &&
					   compare_exact_values(
						   Token_CmpEq,
						   inline_for_depth,
						   exact_value_i64(0),
					   )) {
				error(
					operand.expr,
					"An '#unroll for' expression must be known at compile time",
				)
			}
		}
	} // NOTE(zhiayang): again, declaring a variable immediately after a label... weird.

	lhs := [2]^Ast{irs.val0, irs.val1}
	rhs := [2]^Type{val0, val1}

	for i in 0 ..< 2 {
		if lhs[i] == nil {
			continue
		}
		name := lhs[i]
		type := rhs[i]

		entity: ^Entity
		if name.kind == Ast_Ident {
			token := name.Ident.token
			str := token.string
			found: ^Entity

			if !is_blank_ident(str) {
				found = scope_lookup_current(
					ctx.scope,
					name.Ident.interned,
					name.Ident.hash,
				)
			}
			if found == nil {
				entity = alloc_entity_variable(
					ctx.scope,
					token,
					type,
					EntityState_Resolved,
				)
				sync.atomic_or(&entity.flags, EntityFlag_Value)
				add_entity_definition(&ctx.checker.info, name, entity)
			} else {
				pos := found.token.pos
				error(
					token,
					"Redeclaration of '%s' in this scope\n\tat %s",
					str,
					token_pos_to_string(pos),
				)
				entity = found
			}
		} else {
			error_var_decl_identifier(name)
		}

		if entity == nil {
			entity = alloc_entity_dummy_variable(builtin_pkg.scope, ast_token(name))
		}

		index := entity_count
		entity_count += 1
		entities[index] = entity

		if type == nil {
			entity.type = t_invalid
			sync.atomic_or(&entity.flags, EntityFlag_Used)}
	}

	for i in 0 ..< entity_count {
		add_entity(ctx, ctx.scope, sync.atomic_load(&entities[i].identifier), entities[i])
	}

	// NOTE(bill): Minimize the amount of nesting of an '#unroll for'
	prev_inline_for_depth := ctx.inline_for_depth
	defer ctx.inline_for_depth = prev_inline_for_depth
	{
		v := exact_value_to_i64(inline_for_depth)
		if v <= 0 {
			// Do nothing
		} else {
			ctx.inline_for_depth = max(ctx.inline_for_depth, 1) * v
		}

		if ctx.inline_for_depth >= MAX_INLINE_FOR_DEPTH &&
		   prev_inline_for_depth < MAX_INLINE_FOR_DEPTH {
			begin_error_block()
			defer end_error_block()
			if prev_inline_for_depth > 0 {
				error(
					node,
					"Nested '#unroll for' loop cannot be inlined as it exceeds the maximum '#unroll for' depth (%d levels >= %d maximum levels)",
					v,
					i64(MAX_INLINE_FOR_DEPTH),
				)
			} else {
				error(
					node,
					"'#unroll for' loop cannot be inlined as it exceeds the maximum '#unroll for' depth (%d levels >= %d maximum levels)",
					v,
					i64(MAX_INLINE_FOR_DEPTH),
				)
			}
			error_line(
				"\tUse a normal 'for' loop instead by removing the 'inline' prefix\n",
			)
			ctx.inline_for_depth = MAX_INLINE_FOR_DEPTH
		}
	}

	new_flags := mod_flags &~ Stmt_BreakAllowed &~ Stmt_ContinueAllowed
	check_stmt(ctx, irs.body, new_flags)
}
check_switch_stmt :: proc(ctx: ^CheckerContext, node: ^Ast, mod_flags: u32) {
	assert(node.kind == Ast_SwitchStmt)
	ss := &node.SwitchStmt
	x: Operand
	// Tagless switch cases are independent predicates, not case values.
	check_duplicate_cases := ss.tag != nil

	mod_flags := mod_flags | Stmt_BreakAllowed | Stmt_FallthroughAllowed
	check_open_scope(ctx, node)
	defer check_close_scope(ctx)
	check_label(ctx, ss.label, node)
	if ss.init != nil {
		check_stmt(ctx, ss.init, 0)
	}
	if ss.tag != nil {
		check_expr(ctx, &x, ss.tag)
		check_assignment(ctx, &x, nil, "switch expression")
		if x.type == nil {
			return
		}
	} else {
		x.mode = Addressing_Constant
		x.type = t_untyped_bool
		x.value = exact_value_bool(true)
		token: Token
		token.pos = ast_token(ss.body).pos
		token.string = "true"
		token.flags = u8(TokenFlag_Synthesized)
		x.expr = alloc_ast_node(nil, Ast_Ident)
		x.expr.Ident.token = token
	}

	// NOTE(bill): Check for multiple defaults
	first_default: ^Ast
	assert(ss.body.kind == Ast_BlockStmt)
	bs := &ss.body.BlockStmt
	for stmt in bs.stmts {
		default_stmt: ^Ast
		if stmt.kind == Ast_CaseClause {
			cc := &stmt.CaseClause
			if len(cc.list) == 0 {
				default_stmt = stmt
			}
		} else {
			error(stmt, "Invalid AST - expected case clause")
		}
		if default_stmt != nil {
			if first_default != nil {
				pos := ast_token(first_default).pos
				error(
					stmt,
					"multiple default clauses\n\tfirst at %s",
					token_pos_to_string(pos),
				)
			} else {
				first_default = default_stmt
			}
		}
	}
	is_partial := ss.partial
	if is_partial {
		if !is_type_enum(x.type) {
			error(
				x.expr,
				"#partial switch statement can be only used with an enum type",
			)
		}
	}
	seen: SeenMap // NOTE(bill): Multimap, Key: ExactValue
	defer multi_map_destroy(&seen)
	for stmt in bs.stmts {
		if stmt.kind != Ast_CaseClause {
			// NOTE(bill): error handled by above multiple default checker
			continue
		}
		cc := &stmt.CaseClause
		for expr_ in cc.list {
			expr := unparen_expr(expr_)
			if is_ast_range(expr) {
				assert(expr.kind == Ast_BinaryExpr)
				be := &expr.BinaryExpr
				lhs, rhs: Operand
				check_expr_with_type_hint(ctx, &lhs, be.left, x.type)
				if x.mode == Addressing_Invalid {
					continue
				}
				if lhs.mode == Addressing_Invalid {
					continue
				}
				check_expr_with_type_hint(ctx, &rhs, be.right, x.type)
				if rhs.mode == Addressing_Invalid {
					continue
				}
				if !is_type_ordered(x.type) {
					str := type_to_string(x.type)
					error(
						expr,
						"Unordered type '%s', is invalid for an interval expression",
						strings.to_string(str),
					)
					gb_string_free(str)
					continue
				}
				// NOTE: like a single case value, the bounds take the type of the switch tag, otherwise
				// untyped bounds would default to their own type (e.g. 'string' for a 'cstring' tag) (#7853)
				convert_to_typed(ctx, &lhs, x.type)
				if lhs.mode == Addressing_Invalid {
					continue
				}
				convert_to_typed(ctx, &rhs, x.type)
				if rhs.mode == Addressing_Invalid {
					continue
				}
				upper_op := Token_Invalid
				#partial switch be.op.kind {
				case Token_Ellipsis, Token_RangeFull:
					upper_op = Token_LtEq
				case Token_RangeHalf:
					upper_op = Token_Lt
				case:
					panic("Invalid range operator")
				}
				a, b := lhs, rhs
				check_comparison(ctx, expr, &a, &x, Token_LtEq)
				if a.mode == Addressing_Invalid {
					continue
				}
				check_comparison(ctx, expr, &b, &x, upper_op)
				if b.mode == Addressing_Invalid {
					continue
				}
				a1, b1 := lhs, rhs
				check_comparison(ctx, expr, &a1, &b1, Token_LtEq)
				if check_duplicate_cases {
					add_to_seen_map(ctx, &seen, upper_op, &x, &lhs, &rhs)
				}
				if is_type_cstring16(x.type) {
					add_package_dependency(ctx, "runtime", "cstring16_le")
					add_package_dependency(ctx, "runtime", "cstring16_lt")
				} else if is_type_cstring(x.type) {
					add_package_dependency(ctx, "runtime", "cstring_le")
					add_package_dependency(ctx, "runtime", "cstring_lt")
				} else if is_type_string16(x.type) {
					// NOTE(bill): Force dependency for strings here
					add_package_dependency(ctx, "runtime", "string16_le")
					add_package_dependency(ctx, "runtime", "string16_lt")
				} else if is_type_string(x.type) {
					// NOTE(bill): Force dependency for strings here
					add_package_dependency(ctx, "runtime", "string_le")
					add_package_dependency(ctx, "runtime", "string_lt")
				}
			} else {
				y: Operand
				if is_type_typeid(x.type) {
					check_expr_or_type(ctx, &y, expr, x.type)
				} else {
					check_expr_with_type_hint(ctx, &y, expr, x.type)
				}
				if sync.atomic_load(&expr.viral_state_flags) &
					   ViralStateFlag_ContainsDeferredProcedure !=
				   0 {
					error(
						expr,
						"Procedure calls that have an associated deferred procedure are not allowed within case clauses",
					)
				}
				if x.mode == Addressing_Invalid || y.mode == Addressing_Invalid {
					continue
				}
				if y.mode == Addressing_Type {
					t := y.type
					if t == nil || t == t_invalid || is_type_polymorphic(t) {
						error(y.expr, "Invalid type for case clause")
						continue
					}
					t = default_type(t)
					add_type_info_type(ctx, t)
					if check_duplicate_cases {
						add_type_to_seen_map(ctx, &seen, &y)
					}
				} else {
					convert_to_typed(ctx, &y, x.type)
					if y.mode == Addressing_Invalid {
						continue
					}
					// NOTE(bill): the ordering here matters
					z := y
					check_comparison(ctx, expr, &z, &x, Token_CmpEq)
					if z.mode == Addressing_Invalid {
						continue
					}
					if y.mode != Addressing_Constant {
						continue
					}
					update_untyped_expr_type(
						ctx,
						z.expr,
						x.type,
						!is_type_untyped(x.type),
					)
					if check_duplicate_cases {
						add_to_seen_map(ctx, &seen, &y)
					}
				}
			}
		}
		check_open_scope(ctx, stmt)
		check_stmt_list(ctx, cc.stmts[:], mod_flags)
		check_close_scope(ctx)
	}
	if !is_partial && is_type_enum(x.type) {
		et := base_type(x.type)
		assert(is_type_enum(et))
		fields := et.Enum.fields
		unhandled := make([dynamic]^Entity, 0, len(fields), temporary_allocator())
		defer delete(unhandled)
		for f in fields {
			if f.kind != Entity_Constant {
				continue
			}
			v := f.Constant.value
			found := multi_map_find_first(&seen, hash_exact_value(v))
			if found == nil {
				append(&unhandled, f)
			}
		}
		if len(unhandled) > 0 {
			begin_error_block()
			defer end_error_block()
			if len(unhandled) == 1 {
				error_no_newline(
					node,
					"Unhandled switch case: %s",
					unhandled[0].token.string,
				)
			} else {
				error(node, "Unhandled switch cases:")
				for f in unhandled {
					error_line("\t%s\n", f.token.string)
				}
			}
			error_line("\tSuggestion: Was '#partial switch' wanted?\n")
		}
	}
	if is_strict_style(Ast_thread_safe_file(node)) {
		stok := ss.token
		for stmt in bs.stmts {
			if stmt.kind != Ast_CaseClause {
				continue
			}
			ctok := stmt.CaseClause.token
			if ctok.pos.column > stok.pos.column {
				error(
					ctok,
					"With '-strict-style', 'case' statements must share the same column as the 'switch' token",
				)
			}
		}
	}
}
check_valid_type_switch_type :: proc(type: ^Type) -> TypeSwitchKind {
	type := type_deref(type)
	if is_type_union(type) {
		return TypeSwitch_Union
	}
	if is_type_any(type) {
		return TypeSwitch_Any
	}
	return TypeSwitch_Invalid
}
check_type_switch_stmt :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	mod_flags: u32,
) {
	assert(node.kind == .Ast_TypeSwitchStmt)
	ss := &node.TypeSwitchStmt
	x: Operand
	mod_flags := mod_flags | Stmt_BreakAllowed | Stmt_TypeSwitch
	check_open_scope(ctx, node)
	defer check_close_scope(ctx)
	check_label(ctx, ss.label, node)
	if ss.tag.kind != .Ast_AssignStmt {
		error(ss.tag, "Expected an 'in' assignment for this type switch statement")
		return
	}
	as := &ss.tag.AssignStmt
	as_token := ast_token(ss.tag)
	if len(as.lhs) != 1 {
		syntax_error(as_token, "Expected 1 name before 'in'")
		return
	}
	if len(as.rhs) != 1 {
		syntax_error(as_token, "Expected 1 expression after 'in'")
		return
	}
	is_addressed := false
	lhs, rhs := as.lhs[0], as.rhs[0]
	if lhs.kind == .Ast_UnaryExpr && lhs.UnaryExpr.op.kind == .Token_And {
		is_addressed = true
		lhs = lhs.UnaryExpr.expr
	}
	check_expr(ctx, &x, rhs)
	check_assignment(ctx, &x, nil, "type switch expression")
	add_type_info_type(ctx, x.type)
	switch_kind := check_valid_type_switch_type(x.type)
	if switch_kind == .TypeSwitch_Invalid {
		str := type_to_string(x.type)
		error(
			x.expr,
			"Invalid type for this type switch expression, got '%s'",
			strings.to_string(str),
		)
		gb_string_free(str)
		return
	}
	is_partial := ss.partial
	if is_partial {
		if switch_kind != .TypeSwitch_Union {
			error(node, "#partial switch statement may only be used with a union")
		}
	}
	// NOTE(bill): Check for multiple defaults
	first_default: ^Ast
	assert(ss.body.kind == .Ast_BlockStmt)
	bs := &ss.body.BlockStmt
	for stmt in bs.stmts {
		default_stmt: ^Ast
		if stmt.kind == .Ast_CaseClause {
			cc := &stmt.CaseClause
			if len(cc.list) == 0 {default_stmt = stmt}
		} else {
			error(stmt, "Invalid AST - expected case clause")
		}
		if default_stmt != nil {
			if first_default != nil {
				pos := ast_token(first_default).pos
				error(
					stmt,
					"Multiple default clauses\n\tfirst at %s",
					token_pos_to_string(pos),
				)
			} else {first_default = default_stmt}
		}
	}
	if lhs.kind != .Ast_Ident {
		error(rhs, "Expected an identifier, got '%s'", ast_strings[rhs.kind])
		return
	}
	if switch_kind == .TypeSwitch_Union {
		if is_addressed {
			if x.mode != .Addressing_Variable && !is_type_pointer(x.type) {
				error(
					lhs.Ident.token,
					"The element variable '%s' cannot be made addressable",
					lhs.Ident.token.string,
				)
			}
		}
	}
	nil_seen: ^Ast
	seen: TypeSet
	defer type_set_destroy(&seen)
	first_shim_case: ^Ast
	shim_case_count := 0
	for stmt in bs.stmts {
		if stmt.kind != .Ast_CaseClause {
			// NOTE(bill): error handled by above multiple default checker
			continue
		}
		cc := &stmt.CaseClause
		saw_nil := false
		// TODO(bill): Make robust
		bt := base_type(type_deref(x.type))
		if bt.kind == .Type_Union {
			wait_for_record_signal(
				&bt.Union.variants_wait_signal,
				&bt.Union.checking_thread,
			)
		}
		case_type: ^Type
		for type_expr in cc.list {
			if type_expr != nil { 	// Otherwise it's a default expression
				y: Operand
				check_expr_or_type(ctx, &y, type_expr, nil)
				if is_operand_nil(y) {
					if !type_has_nil(type_deref(x.type)) {
						error(
							type_expr,
							"'nil' case is not allowed for the type '%s'",
							strings.to_string(type_to_string(type_deref(x.type))),
						)
						continue
					}
					saw_nil = true
					if nil_seen != nil {
						begin_error_block()
						defer end_error_block()
						error(type_expr, "'nil' case has already been handled previously")
						error_line(
							"\t 'nil' was already previously seen at %s",
							token_pos_to_string(ast_token(nil_seen).pos),
						)
					} else {nil_seen = type_expr}
					case_type = y.type
					continue
				}
				if y.mode != .Addressing_Type {
					str := expr_to_string(type_expr)
					error(
						type_expr,
						"Expected a type as a case, got %s",
						strings.to_string(str),
					)
					gb_string_free(str)
					continue
				}
				if is_type_polymorphic(y.type) {
					str := type_to_string(y.type)
					error(
						type_expr,
						"Invalid use of a polymorphic type '%s' in a type switch case",
						strings.to_string(str),
					)
					gb_string_free(str)
					continue
				}
				seen_type := y.type
				if switch_kind == .TypeSwitch_Union {
					assert(is_type_union(bt))
					tag_type_found := false
					for vt in bt.Union.variants {
						if are_types_identical(vt, y.type) {
							tag_type_found = true
							break
						}
					}
					if !tag_type_found {
						vt := type_info_variant_shim_type(bt, y.type)
						if vt != nil {
							tag_type_found = true
							seen_type = vt
							if first_shim_case == nil {first_shim_case = type_expr}
							shim_case_count += 1
						}
					}
					if !tag_type_found {
						type_str := type_to_string(y.type)
						error(
							y.expr,
							"Unknown variant type, got '%s'",
							strings.to_string(type_str),
						)
						gb_string_free(type_str)
						continue
					}
					case_type = y.type
					add_type_info_type(ctx, seen_type)
				} else if switch_kind == .TypeSwitch_Any {
					case_type = y.type
					add_type_info_type(ctx, y.type)
				} else {
					panic("Unknown type to type switch statement")
				}
				if type_set_update(&seen, seen_type) {
					pos := cc.token.pos
					expr_str := expr_to_string(y.expr)
					error(
						y.expr,
						"Duplicate type case '%s'\n\tprevious type case at %s",
						strings.to_string(expr_str),
						token_pos_to_string(pos),
					)
					gb_string_free(expr_str)
					break
				}
			}
		}
		is_reference := is_addressed
		if len(cc.list) > 1 || saw_nil {case_type = nil}
		if case_type == nil {case_type = type_deref(x.type)}
		if switch_kind == .TypeSwitch_Any {
			if !is_type_untyped(case_type) {add_type_info_type(ctx, case_type)}
		}
		check_open_scope(ctx, stmt)
		{
			tag_var := alloc_entity_variable(
				ctx.scope,
				lhs.Ident.token,
				case_type,
				EntityState_Resolved,
			)
			sync.atomic_or(&tag_var.flags, EntityFlag_Used)
			sync.atomic_or(&tag_var.flags, EntityFlag_SwitchValue)
			if !is_reference {sync.atomic_or(&tag_var.flags, EntityFlag_Value)}
			add_entity(ctx, ctx.scope, lhs, tag_var)
			add_entity_use(ctx, lhs, tag_var)
			add_implicit_entity(ctx, stmt, tag_var)
		}
		check_stmt_list(ctx, cc.stmts[:], mod_flags)
		check_close_scope(ctx)
	}
	if first_shim_case != nil {
		type_str := expr_to_string(first_shim_case)
		if shim_case_count == 1 {
			warning(
				first_shim_case,
				"'case %s' on 'runtime.Type_Info.variant' is deprecated as it now holds pointers; use 'case ^%s'",
				strings.to_string(type_str),
				strings.to_string(type_str),
			)
		} else {
			warning(
				first_shim_case,
				"'case %s' and %d other value cases on 'runtime.Type_Info.variant' are deprecated as it now holds pointers; use 'case ^%s' and so on",
				strings.to_string(type_str),
				shim_case_count - 1,
				strings.to_string(type_str),
			)
		}
		gb_string_free(type_str)
	}
	if !is_partial && is_type_union(type_deref(x.type)) {
		ut := base_type(type_deref(x.type))
		assert(is_type_union(ut))
		variants := ut.Union.variants
		unhandled := make([dynamic]^Type, 0, len(variants), temporary_allocator())
		defer delete(unhandled)
		for t in variants {
			if !type_set_exists(&seen, t) {append(&unhandled, t)}
		}
		if len(unhandled) > 0 {
			begin_error_block()
			defer end_error_block()
			if len(unhandled) == 1 {
				s := type_to_string(unhandled[0])
				error_no_newline(
					node,
					"Unhandled switch case: %s",
					strings.to_string(s),
				)
				gb_string_free(s)
			} else {
				error_no_newline(node, "Unhandled switch cases:\n")
				for t in unhandled {
					s := type_to_string(t)
					error_line("\t%s\n", strings.to_string(s))
					gb_string_free(s)
				}
			}
			error_line("\n")
			error_line("\tSuggestion: Was '#partial switch' wanted?\n")
		}
	}
	if is_strict_style(Ast_thread_safe_file(node)) {
		stok := ss.token
		for stmt in bs.stmts {
			if stmt.kind != .Ast_CaseClause {continue}
			ctok := stmt.CaseClause.token
			if ctok.pos.column > stok.pos.column {
				error(
					ctok,
					"With '-strict-style', 'case' statements must share the same column as the 'switch' token",
				)
			}
		}
	}
}
check_block_stmt_for_errors :: proc(ctx: ^CheckerContext, body: ^Ast) {
	if body.kind != .Ast_BlockStmt {return}
	bs := &body.BlockStmt
	// NOTE(bill, 2020-09-23): This logic is prevent common erros with block statements
	// e.g. if cond { x := 123; } // this is an error
	if bs.scope != nil && bs.scope.elements.count > 0 {
		if bs.scope.parent.node != nil {
			#partial switch bs.scope.parent.node.kind {
			case .Ast_IfStmt,
			     .Ast_ForStmt,
			     .Ast_RangeStmt,
			     .Ast_UnrollRangeStmt,
			     .Ast_SwitchStmt,
			     .Ast_TypeSwitchStmt:
			// TODO(bill): Is this a correct checking system?
			case:
				return
			}
		}
		stmt_count := 0
		the_stmt: ^Ast
		for stmt in bs.stmts {
			assert(stmt != nil)
			#partial switch stmt.kind {
			case .Ast_EmptyStmt, .Ast_BadStmt, .Ast_BadDecl:
			case:
				the_stmt = stmt
				stmt_count += 1
			}
		}
		if stmt_count == 1 {
			if the_stmt.kind == .Ast_ValueDecl {
				for name in the_stmt.ValueDecl.names {
					if name.kind != .Ast_Ident {continue}
					n := name.Ident.token.string
					if n != "_" {error(name, "'%s' declared but not used", n)}
				}
			}
		}
	}
}
all_operands_valid :: proc(operands: [dynamic]Operand) -> bool {
	if any_errors() {
		for o in operands {
			if o.type == t_invalid {return false}
		}
	}
	return true
}
check_stmt_internal_builtin_proc_id :: proc(
	expr: ^Ast,
	id_: ^BuiltinProcId,
) -> bool {
	id := BuiltinProc_Invalid
	e := entity_of_node(expr)
	if e != nil && e.kind == .Entity_Builtin {
		if e.Builtin.id != 0 && e.Builtin.id != i32(BuiltinProc_DIRECTIVE) {
			id = BuiltinProcId(e.Builtin.id)
		}
	}
	if id_ != nil {id_^ = id}
	return id != BuiltinProc_Invalid
}
check_range_stmt :: proc(ctx: ^CheckerContext, node: ^Ast, mod_flags: u32) {
	if node.kind != Ast_RangeStmt {
		fmt.assertf(
			false,
			"expected '%s' got '%s'",
			ast_strings[Ast_RangeStmt],
			ast_strings[node.kind],
		)
	}
	rs := &node.RangeStmt

	check_open_scope(ctx, node)
	check_label(ctx, rs.label, node)

	init: Operand
	if rs.init != nil {
		check_stmt(ctx, rs.init, mod_flags)
	}

	new_flags := mod_flags | Stmt_BreakAllowed | Stmt_ContinueAllowed

	vals := make([dynamic]^Type, 0, 2, temporary_allocator())
	defer delete(vals)
	entities := make([dynamic]^Entity, 0, 2, temporary_allocator())
	defer delete(entities)
	is_map := false
	is_bit_set := false
	is_soa := false
	is_reverse := rs.reverse

	expr := unparen_expr(rs.expr)

	rhs_operand: Operand

	is_range := false
	is_possibly_addressable := true
	max_val_count := 2

	skip_expr_range_stmt: {
		if is_ast_range(expr) {
			if expr.kind != Ast_BinaryExpr {
				fmt.assertf(
					false,
					"expected '%s' got '%s'",
					ast_strings[Ast_BinaryExpr],
					ast_strings[expr.kind],
				)
			}
			ie := &expr.BinaryExpr
			x: Operand
			y: Operand

			is_possibly_addressable = false
			is_range = true

			ok := check_range(ctx, expr, true, &x, &y, nil)
			if !ok {
				break skip_expr_range_stmt
			}
			append(&vals, x.type)
			append(&vals, t_int)

			if is_reverse {
				error(
					node,
					"#reverse for is not supported with ranges, prefer an explicit for loop with init, condition, and post arguments",
				)
			}
		} else {
			operand := Operand {
				mode = Addressing_Invalid,
			}
			check_expr_base(ctx, &operand, expr, nil)
			error_operand_no_value(&operand)

			if operand.mode == Addressing_Type {
				if !is_type_enum(operand.type) {
					t := type_to_string(operand.type)
					error(
						operand.expr,
						"Cannot iterate over the type '%s'",
						strings.to_string(t),
					)
					gb_string_free(t)
					break skip_expr_range_stmt
				} else {
					is_possibly_addressable = false

					if is_reverse {
						error(node, "#reverse for is not supported for enum types")
					}
					append(&vals, operand.type)
					append(&vals, t_int)
					add_type_info_type(ctx, operand.type)
					if build_context.no_rtti {
						error(
							node,
							"Iteration over an enum type is not allowed runtime type information (RTTI) has been disallowed",
						)
					}
					break skip_expr_range_stmt
				}
			} else if operand.mode != Addressing_Invalid {
				if operand.mode == Addressing_OptionalOk ||
				   operand.mode == Addressing_OptionalOkPtr {
					expr := unparen_expr(operand.expr)
					if expr.kind != Ast_TypeAssertion { 	// Only for procedure calls
						end_type: ^Type
						check_promote_optional_ok(ctx, &operand, nil, &end_type, false)
						if is_type_boolean(end_type) {
							check_promote_optional_ok(ctx, &operand, nil, &end_type, true)
						}
					}
				}
				is_ptr := is_type_pointer(operand.type)
				t := base_type(type_deref(operand.type))

				#partial switch t.kind {
				case Type_Basic:
					if t.Basic.kind == Basic_string16 {
						is_possibly_addressable = false
						append(&vals, t_rune)
						append(&vals, t_int)
						if is_reverse {
							add_package_dependency(
								ctx,
								"runtime",
								"string16_decode_last_rune",
							)
						} else {
							add_package_dependency(ctx, "runtime", "string16_decode_rune")
						}
					} else if t.Basic.kind == Basic_string ||
					   t.Basic.kind == Basic_UntypedString {
						is_possibly_addressable = false
						append(&vals, t_rune)
						append(&vals, t_int)
						if is_reverse {
							add_package_dependency(ctx, "runtime", "string_decode_last_rune")
						} else {
							add_package_dependency(ctx, "runtime", "string_decode_rune")
						}
					}

				case Type_BitSet:
					append(&vals, t.BitSet.elem)
					max_val_count = 1
					is_bit_set = true
					is_possibly_addressable = false
					add_type_info_type(ctx, operand.type)
					if build_context.no_rtti && is_type_enum(t.BitSet.elem) {
						error(
							node,
							"Iteration over a bit_set of an enum is not allowed runtime type information (RTTI) has been disallowed",
						)
					}
					if len(rs.vals) == 1 &&
					   rs.vals[0] != nil &&
					   rs.vals[0].kind == Ast_Ident {
						ident := &rs.vals[0].Ident
						found := scope_lookup(ctx.scope, ident.interned, ident.hash)
						if found != nil && are_types_identical(found.type, t.BitSet.elem) {
							begin_error_block()
							defer end_error_block()
							name := ident.token.string
							s := expr_to_string(expr)
							error(
								rs.vals[0],
								"'%s' shadows a previous declaration which might be ambiguous with 'for (%s in %s)'",
								name,
								name,
								strings.to_string(s),
							)
							error_line(
								"\tSuggestion: Use a different identifier if iteration is wanted, or surround in parentheses if a normal for loop is wanted\n",
							)
							gb_string_free(s)
						}
					}

				case Type_EnumeratedArray:
					is_possibly_addressable =
						operand.mode == Addressing_Variable || is_ptr
					append(&vals, t.EnumeratedArray.elem)
					append(&vals, t.EnumeratedArray.index)

				case Type_Array:
					// for #soa container with array element type, the element carries Addressing_SoaVariable,
					// rather than Addressing_Variable; the element itself has no address,
					// but each component does, so for &v in soa[i] is addressable
					is_possibly_addressable =
						operand.mode == Addressing_Variable ||
						operand.mode == Addressing_SoaVariable ||
						is_ptr
					append(&vals, t.Array.elem)
					append(&vals, t_int)

				case Type_FixedCapacityDynamicArray:
					is_possibly_addressable =
						operand.mode == Addressing_Variable || is_ptr
					append(&vals, t.FixedCapacityDynamicArray.elem)
					append(&vals, t_int)

				case Type_DynamicArray:
					is_possibly_addressable = true
					append(&vals, t.DynamicArray.elem)
					append(&vals, t_int)

				case Type_Slice:
					is_possibly_addressable = true
					append(&vals, t.Slice.elem)
					append(&vals, t_int)

				case Type_Map:
					is_possibly_addressable = true
					is_map = true
					append(&vals, t.Map.key)
					append(&vals, t.Map.value)
					if is_reverse {
						error(
							node,
							"#reverse for is not supported for map types, as maps are unordered",
						)
					}
					if len(rs.vals) == 1 &&
					   rs.vals[0] != nil &&
					   rs.vals[0].kind == Ast_Ident {
						ident := &rs.vals[0].Ident
						found := scope_lookup(ctx.scope, ident.interned, ident.hash)
						if found != nil && are_types_identical(found.type, t.Map.key) {
							begin_error_block()
							defer end_error_block()
							name := ident.token.string
							s := expr_to_string(expr)
							error(
								rs.vals[0],
								"'%s' shadows a previous declaration which might be ambiguous with 'for (%s in %s)'",
								name,
								name,
								strings.to_string(s),
							)
							error_line(
								"\tSuggestion: Use a different identifier if iteration is wanted, or surround in parentheses if a normal for loop is wanted\n",
							)
							gb_string_free(s)
						}
					}

				case Type_Tuple:
					is_possibly_addressable = false

					count := len(t.Tuple.variables)
					if count < 1 {
						begin_error_block()
						defer end_error_block()
						check_not_tuple(ctx, &operand)
						error_line(
							"\tMultiple return valued parameters in a range statement are limited to a minimum of 1 usable values with a trailing boolean for the conditional, got %d\n",
							count,
						)
						break
					}
					MAXIMUM_COUNT :: 20
					if count > MAXIMUM_COUNT {
						begin_error_block()
						defer end_error_block()
						check_not_tuple(ctx, &operand)
						error_line(
							"\tMultiple return valued parameters in a range statement are limited to a maximum of %d usable values with a trailing boolean for the conditional, got %d\n",
							int(MAXIMUM_COUNT),
							count,
						)
						break
					}

					cond_type := t.Tuple.variables[count - 1].type
					if !is_type_boolean(cond_type) {
						s := type_to_string(cond_type)
						error(
							operand.expr,
							"The final type of %d-valued expression must be a boolean, got %s",
							count,
							strings.to_string(s),
						)
						gb_string_free(s)
						break
					}

					max_val_count = count - 1

					for e in t.Tuple.variables {
						append(&vals, e.type)
					}

					do_break := false
					for i := len(rs.vals) - 1; i >= 0; i -= 1 {
						if rs.vals[i] != nil && count < i + 2 {
							s := type_to_string(t)
							error(
								operand.expr,
								"Expected a %d-valued expression on the rhs, got (%s)",
								i + 2,
								strings.to_string(s),
							)
							gb_string_free(s)
							do_break = true
							break
						}
					}

					if is_reverse {
						error(
							node,
							"#reverse for is not supported for multiple return valued parameters",
						)
					}

					expr := unparen_expr(operand.expr)
					if expr.kind == Ast_CallExpr {
						p := base_type(type_of_expr(expr.CallExpr.proc_))
						if p != nil && p.kind == Type_Proc {
							if p.Proc.require_results {
								if len(rs.vals) < max_val_count {
									start := ast_token(rs.vals[0]).pos
									end := ast_end_pos(rs.vals[len(rs.vals) - 1])
									error_range(
										start,
										end,
										"Expected %d identifier%s, got %d",
										max_val_count,
										max_val_count == 1 ? "" : "s",
										len(rs.vals),
									)
								}
							}
						}
					}

				case Type_Struct:
					if t.Struct.soa_kind != StructSoa_None {
						if soa_has_inline_fields(t) {
							is_possibly_addressable =
								operand.mode == Addressing_Variable || is_ptr
						} else {
							is_possibly_addressable = true
						}
						is_soa = true
						append(&vals, t.Struct.soa_elem)
						append(&vals, t_int)
					}
				}
			}

			if len(vals) == 0 || vals[0] == nil {
				s := expr_to_string(operand.expr)
				t := type_to_string(operand.type)
				defer gb_string_free(s)
				defer gb_string_free(t)

				begin_error_block()
				defer end_error_block()

				error(
					operand.expr,
					"Cannot iterate over '%s' of type '%s'",
					strings.to_string(s),
					strings.to_string(t),
				)

				if len(rs.vals) == 1 {
					t := type_deref(operand.type)
					if t != nil && (is_type_map(t) || is_type_bit_set(t)) {
						v := expr_to_string(rs.vals[0])
						defer gb_string_free(v)
						error_line(
							"\tSuggestion: place parentheses around the expression\n",
						)
						error_line(
							"\t            for (%s in %s) {\n",
							strings.to_string(v),
							strings.to_string(s),
						)
					}
				}
			}
		}
	} // NOTE(zhiayang): again, declaring a variable immediately after a label... weird.

	if len(rs.vals) > max_val_count {
		error(
			rs.vals[max_val_count],
			"Expected a maximum of %d identifier%s, got %d",
			max_val_count,
			max_val_count == 1 ? "" : "s",
			len(rs.vals),
		)
	}

	rhs := vals[:]
	lhs := temporary_slice_make(^Ast, len(rhs))
	defer delete(lhs, temporary_allocator())
	copy(lhs, rs.vals)

	addressable_index := int(is_map)

	for i in 0 ..< len(rhs) {
		if lhs[i] == nil {
			continue
		}
		name := lhs[i]
		type := rhs[i]
		entity: ^Entity

		is_addressed := false
		if name.kind == Ast_UnaryExpr && name.UnaryExpr.op.kind == Token_And {
			is_addressed = true
			name = name.UnaryExpr.expr
		}
		if name.kind == Ast_Ident {
			token := name.Ident.token
			str := token.string
			found: ^Entity

			if !is_blank_ident(str) {
				found = scope_lookup_current(
					ctx.scope,
					name.Ident.interned,
					name.Ident.hash,
				)
			}
			if found == nil {
				entity = alloc_entity_variable(
					ctx.scope,
					token,
					type,
					EntityState_Resolved,
				)
				if !is_range {
					sync.atomic_or(&entity.flags, EntityFlag_ForValue)}
				sync.atomic_or(&entity.flags, EntityFlag_Value)
				sync.atomic_store(&entity.identifier, name)
				entity.Variable.for_loop_parent_type = type_of_expr(expr)

				if is_addressed {
					if is_possibly_addressable && i == addressable_index {
						sync.atomic_and(&entity.flags, ~u64(EntityFlag_Value))} else {
						idx_name :=
							is_map ? "key" : (is_bit_set || i == 0) ? "element" : "index"
						error(
							token,
							"The %s variable '%s' cannot be made addressable",
							idx_name,
							str,
						)
					}
				}
				if is_soa {
					if i == 0 {
						sync.atomic_or(&entity.flags, EntityFlag_SoaPtrField)}
				}

				add_entity_definition(&ctx.checker.info, name, entity)
			} else {
				pos := found.token.pos
				error(
					token,
					"Redeclaration of '%s' in this scope\n" + "\tat %s",
					str,
					token_pos_to_string(pos),
				)
				entity = found
			}
		} else {
			error_var_decl_identifier(name)
		}

		if entity == nil {
			entity = alloc_entity_dummy_variable(builtin_pkg.scope, ast_token(name))
			sync.atomic_store(&entity.identifier, name) // might not be an identifier
		}

		append(&entities, entity)

		if type == nil {
			entity.type = t_invalid
			sync.atomic_or(&entity.flags, EntityFlag_Used)}
	}

	for e in entities {
		d := decl_info_of_entity(e)
		assert(d == nil)
		add_entity(ctx, ctx.scope, sync.atomic_load(&e.identifier), e)
		d = make_decl_info(ctx.scope, ctx.decl)
		add_entity_and_decl_info(ctx, sync.atomic_load(&e.identifier), e, d)
	}

	check_stmt(ctx, rs.body, new_flags)

	check_close_scope(ctx)
}
check_value_decl_stmt :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	mod_flags: u32,
) {
	assert(node.kind == Ast_ValueDecl)
	vd := &node.ValueDecl
	if !vd.is_mutable {
		// constant value declaration
		// NOTE(bill): Check `_` declarations
		for name in vd.names {
			if is_blank_ident(name) {
				e := sync.atomic_load(&name.Ident.entity)
				d := decl_info_of_entity(e)
				if d != nil {check_entity_decl(ctx, e, d, nil)}
			}
		}
		return
	}
	entities := make([]^Entity, len(vd.names), permanent_allocator())
	entity_count := 0
	new_name_count := 0
	for name in vd.names {
		entity: ^Entity
		if name.kind != Ast_Ident {
			error_var_decl_identifier(name)
		} else {
			token := name.Ident.token
			str := token.string
			found: ^Entity
			// NOTE(bill): Ignore assignments to '_'
			if !is_blank_ident(str) {
				found = scope_lookup_current(
					ctx.scope,
					name.Ident.interned,
					name.Ident.hash,
				)
				new_name_count += 1
			}
			if found == nil {
				entity = alloc_entity_variable(ctx.scope, token, nil)
				sync.atomic_store(&entity.identifier, name)
				add_semantic_ident(ctx.info, name, entity, true)
				add_semantic_attributes(ctx.info, entity, &vd.attributes)
				fl := ctx.foreign_context.curr_library
				if fl != nil {
					assert(fl.kind == Ast_Ident)
					entity.Variable.is_foreign = true
					entity.Variable.foreign_library_ident = fl
				}
			} else {
				pos := found.token.pos
				error(
					token,
					"Redeclaration of '%s' in this scope\n\tat %s",
					str,
					token_pos_to_string(pos),
				)
				entity = found
			}
		}
		if entity ==
		   nil {entity = alloc_entity_dummy_variable(builtin_pkg.scope, ast_token(name))}
		sync.atomic_store(&entity.parent_proc_decl, ctx.curr_proc_decl)
		entities[entity_count] = entity
		entity_count += 1
		if name.kind == Ast_Ident {sync.atomic_store(&name.Ident.entity, entity)}
	}
	if new_name_count == 0 {
		begin_error_block()
		defer end_error_block()
		error(node, "No new declarations on the left hand side")
		all_underscore := true
		for name in vd.names {
			if name.kind == Ast_Ident {
				if !is_blank_ident(name) {all_underscore = false; break}
			} else {all_underscore = false; break}
		}
		if all_underscore {error_line("\tSuggestion: Try changing the declaration (:=) to an assignment (=)\n")}
	}
	init_type: ^Type
	if vd.type != nil {
		init_type = check_type(ctx, vd.type)
		if init_type == nil {init_type = t_invalid
		} else if is_type_polymorphic(base_type(init_type)) {
			str := type_to_string(init_type)
			error(
				vd.type,
				"Invalid use of a polymorphic type '%s' in variable declaration",
				strings.to_string(str),
			)
			gb_string_free(str)
			init_type = t_invalid
		}
		if init_type == t_invalid &&
		   entity_count == 1 &&
		   (mod_flags & (Stmt_BreakAllowed | Stmt_FallthroughAllowed)) != 0 {
			e := entities[0]
			if e != nil &&
			   e.token.string ==
				   "default" {warning(e.token, "Did you mean 'case:'?")}
		}
	}
	// TODO NOTE(bill): This technically checks things multple times
	ac := make_attribute_context(
		ctx.foreign_context.link_prefix,
		ctx.foreign_context.link_suffix,
	)
	var_decl_attribute_ := DeclAttributeProc(var_decl_attribute)
	check_decl_attributes(ctx, vd.attributes, &var_decl_attribute_, &ac)
	for i in 0 ..< entity_count {
		e := entities[i]
		assert(e != nil)
		if (sync.atomic_load(&e.flags) & EntityFlag_Visited) != 0 {e.type = t_invalid; continue}
		sync.atomic_or(&e.flags, EntityFlag_Visited)
		sync.atomic_store(&e.state, EntityState_InProgress)
		if e.type == nil {e.type = init_type; sync.atomic_store(&e.state, EntityState_Resolved)}
		ac.link_name = handle_link_name(
			ctx,
			e.token,
			ac.link_name,
			ac.link_prefix,
			ac.link_suffix,
		)
		if len(ac.link_name) > 0 {e.Variable.link_name = ac.link_name}
		e.Variable.custom_align = ac.align
		sync.atomic_and(&e.flags, ~u64(EntityFlag_Static))
		if ac.is_static {
			name := e.token.string
			if name ==
			   "_" {error(e.token, "The 'static' attribute is not allowed to be applied to '_'")
			} else {
				sync.atomic_or(&e.flags, EntityFlag_Static)
				if ctx.in_defer {error(e.token, "'static' variables cannot be declared within a defer statement")}
			}
		}
		if ac.rodata {
			if ac.is_static {e.Variable.is_rodata = true
			} else {error(
					e.token,
					"Only global or @(static) variables can have @(rodata) applied",
				)}
		}
		if ac.thread_local_model != "" {
			name := e.token.string
			if name ==
			   "_" {error(e.token, "The 'thread_local' attribute is not allowed to be applied to '_'")
			} else {
				sync.atomic_or(&e.flags, EntityFlag_Static)
				if ctx.in_defer {error(e.token, "'thread_local' variables cannot be declared within a defer statement")}
			}
			if !build_context.no_thread_local {e.Variable.thread_local_model = ac.thread_local_model}
		}
		if ac.is_static &&
		   ac.thread_local_model !=
			   "" {error(e.token, "The 'static' attribute is not needed if 'thread_local' is applied")}
	}
	// NOTE(bill): This is to improve error handling for things like `x: [?]T = {...}`
	prev_type_hint_expr := ctx.type_hint_expr
	ctx.type_hint_expr = vd.type
	check_init_variables(
		ctx,
		raw_data(entities),
		entity_count,
		vd.values[:],
		"variable declaration",
	)
	ctx.type_hint_expr = prev_type_hint_expr
	check_arity_match(ctx, vd, false)
	for i in 0 ..< entity_count {
		e := entities[i]
		if e.Variable.is_foreign {
			if len(vd.values) >
			   0 {error(e.token, "A foreign variable declaration cannot have a default value")}
			name := e.token.string
			if len(e.Variable.link_name) > 0 {name = e.Variable.link_name}
			if len(vd.values) >
			   0 {error(e.token, "A foreign variable declaration cannot have a default value")}
			init_entity_foreign_library(ctx, e)
			add_link_name_use(ctx.info, name, e, ctx.decl, LinkNameUse_Variable)
		} else if (sync.atomic_load(&e.flags) & EntityFlag_Static) != 0 {
			if len(vd.values) > 0 {
				if entity_count !=
				   len(
					   vd.values,
				   ) {error(e.token, "A static variable declaration with a default value must be constant")
				} else {
					value := vd.values[i]
					if value.tav.mode !=
					   Addressing_Constant {error(e.token, "A static variable declaration with a default value must be constant")}
				}
			}
		}
		add_entity(ctx, ctx.scope, sync.atomic_load(&e.identifier), e)
	}
	if vd.is_using {
		token := ast_token(node)
		if vd.type != nil && entity_count > 1 {
			error(
				token,
				"'using' can only be applied to one variable of the same type",
			)
			// NOTE(bill): `using` will only be applied to a single declaration
		}
		for entity_index in 0 ..< 1 {
			e := entities[entity_index]
			if e == nil {continue}
			if e.kind != Entity_Variable {continue}
			name := e.token.string
			t := base_type(type_deref(e.type))
			if is_blank_ident(
				name,
			) {error(token, "'using' cannot be applied variable declared as '_'")
			} else if is_type_struct(t) || is_type_raw_union(t) {
				begin_error_block()
				defer end_error_block()
				scope := t.Struct.scope
				assert(scope != nil)
				it := scope_map_begin(&scope.elements)
				end := scope_map_end(&scope.elements)
				for !ScopeMapIterator_operator_equal(&it, end) {
					entry := ScopeMapIterator_operator_cast(&it)
					f := entry[0].value
					if f.kind == Entity_Variable {
						uvar := alloc_entity_using_variable(
							e,
							f.token,
							f.type,
							sync.atomic_load(&e.identifier),
						)
						sync.atomic_or(&uvar.flags, sync.atomic_load(&e.flags) & EntityFlag_Value)
						prev := scope_insert(ctx.scope, uvar)
						if prev !=
						   nil {error(token, "Namespace collision while 'using' '%s' of: %s", name, prev.token.string); return}
					}
					ScopeMapIterator_operator_increment(&it)
				}
				add_entity_use(ctx, nil, e)
			} else {
				// NOTE(bill): skip the rest to remove extra errors
				error(
					token,
					"'using' can only be applied to variables of type struct or raw_union",
				)
				return
			}
		}
	}
}
check_expr_stmt :: proc(ctx: ^CheckerContext, node: ^Ast) {
	assert(node.kind == Ast_ExprStmt)
	es := &node.ExprStmt
	operand := Operand {
		mode = Addressing_Invalid,
	}
	kind := check_expr_base(ctx, &operand, es.expr, nil)
	#partial switch operand.mode {
	case Addressing_Type:
		str := type_to_string(operand.type)
		error(
			node,
			"'%s' is not an expression but a type and cannot be used as a statement",
			strings.to_string(str),
		)
		gb_string_free(str)
	case Addressing_NoValue:
		return
	}
	if kind == Expr_Stmt {return}
	expr := strip_or_return_expr(operand.expr)
	if expr != nil && expr.kind == Ast_CallExpr {
		builtin_id := BuiltinProc_Invalid
		do_require := false
		ce := &expr.CallExpr
		t := base_type(type_of_expr(ce.proc_))
		if t != nil && t.kind == Type_Proc {do_require = t.Proc.require_results
		} else if check_stmt_internal_builtin_proc_id(ce.proc_, &builtin_id) {
			bp := &builtin_procs[builtin_id]
			// NOTE(Jeroen): diverging builtins like `unreachable` have no results to be handled
			do_require = bp.kind == Expr_Expr && !bp.ignore_results && !bp.diverging
		}
		if do_require {
			expr_str := expr_to_string(ce.proc_)
			defer gb_string_free(expr_str)
			if builtin_id != BuiltinProc_Invalid {
				real_name := builtin_procs[builtin_id].name
				if real_name != strings.to_string(expr_str) {
					error(
						node,
						"'%s' ('%s.%s') requires that its results must be handled",
						strings.to_string(expr_str),
						builtin_proc_pkg_name[builtin_procs[builtin_id].pkg],
						real_name,
					)
					return
				}
			}
			error(
				node,
				"'%s' requires that its results must be handled",
				strings.to_string(expr_str),
			)
		}
		return
	} else if expr != nil && expr.kind == Ast_SelectorCallExpr {
		builtin_id := BuiltinProc_Invalid
		do_require := false
		se := &expr.SelectorCallExpr
		assert(se.call.kind == Ast_CallExpr)
		ce := &se.call.CallExpr
		t := base_type(type_of_expr(ce.proc_))
		if t == nil {
			expr_str := expr_to_string(ce.proc_)
			error(
				node,
				"'%s' is not a value field nor procedure",
				strings.to_string(expr_str),
			)
			gb_string_free(expr_str)
			return
		}
		if t.kind == Type_Proc {do_require = t.Proc.require_results
		} else if check_stmt_internal_builtin_proc_id(ce.proc_, &builtin_id) {
			bp := &builtin_procs[builtin_id]
			do_require = bp.kind == Expr_Expr && !bp.ignore_results
		}
		if do_require {
			expr_str := expr_to_string(ce.proc_)
			error(
				node,
				"'%s' requires that its results must be handled",
				strings.to_string(expr_str),
			)
			gb_string_free(expr_str)
		}
		return
	}
	begin_error_block()
	defer end_error_block()
	expr_str := expr_to_string(operand.expr)
	error(node, "Expression is not used: '%s'", strings.to_string(expr_str))
	gb_string_free(expr_str)
	if operand.expr.kind == Ast_BinaryExpr {
		assert(operand.expr.kind == Ast_BinaryExpr)
		be := &operand.expr.BinaryExpr
		if be.op.kind != Token_CmpEq {return}
		#partial switch be.left.tav.mode {
		case Addressing_Context,
		     Addressing_Variable,
		     Addressing_MapIndex,
		     Addressing_SoaVariable:
			lhs := expr_to_string(be.left)
			rhs := expr_to_string(be.right)
			error_line("\tSuggestion: Did you mean to do an assignment?\n")
			error_line(
				"\t            '%s = %s;'\n",
				strings.to_string(lhs),
				strings.to_string(rhs),
			)
			gb_string_free(rhs)
			gb_string_free(lhs)
		}
	}
}
check_assign_stmt :: proc(ctx: ^CheckerContext, node: ^Ast) {
	assert(node.kind == .Ast_AssignStmt)
	as := &node.AssignStmt
	if as.op.kind == .Token_Eq {
		// a, b, c = 1, 2, 3;  // Multisided
		lhs_count := len(as.lhs)
		if lhs_count == 0 {
			error(as.op, "Missing LHS in assignment statement")
			return
		}
		// NOTE(bill): If there is a bad syntax error, rhs > lhs which would mean there would need to be
		// an extra allocation
		lhs_operands := make(
			[dynamic]Operand,
			lhs_count,
			lhs_count,
			temporary_allocator(),
		)
		defer delete(lhs_operands)
		rhs_operands := make(
			[dynamic]Operand,
			0,
			2 * lhs_count,
			temporary_allocator(),
		)
		defer delete(rhs_operands)
		for i in 0 ..< len(as.lhs) {
			if is_blank_ident(as.lhs[i]) {
				o := &lhs_operands[i]
				o.expr = as.lhs[i]
				o.mode = .Addressing_Value
			} else {
				ctx.assignment_lhs_hint = unparen_expr(as.lhs[i])
				check_expr(ctx, &lhs_operands[i], as.lhs[i])
			}
		}
		ctx.assignment_lhs_hint = nil // Reset the assignment_lhs_hint
		check_assignment_arguments(ctx, &lhs_operands, &rhs_operands, as.rhs)
		lhs_to_ignore := make([]bool, lhs_count, temporary_allocator())
		defer delete(lhs_to_ignore)
		rhs_count := len(rhs_operands)
		max_ := min(lhs_count, rhs_count)
		for i in 0 ..< max_ {
			if lhs_to_ignore[i] {continue}
			check_assignment_variable(
				ctx,
				&lhs_operands[i],
				&rhs_operands[i],
				"assignment",
			)
		}
		if lhs_count != rhs_count {
			error(
				as.lhs[0],
				"Assignment count mismatch '%d' = '%d'",
				lhs_count,
				rhs_count,
			)
		}
	} else {
		// a += 1; // Single-sided
		op := as.op
		if len(as.lhs) != 1 || len(as.rhs) != 1 {
			error(
				op,
				"Assignment operator '%s' requires single-valued operands",
				op.string,
			)
			return
		}
		if !(op.kind > .Token__AssignOpBegin && op.kind < .Token__AssignOpEnd) {
			error(op, "Unknown assignment operator '%s'", op.string)
			return
		}
		lhs := Operand {
			mode = .Addressing_Invalid,
		}
		rhs := Operand {
			mode = .Addressing_Invalid,
		}
		binary_expr := alloc_ast_node(Ast_file(node), .Ast_BinaryExpr)
		be := &binary_expr.BinaryExpr
		be.op = op
		be.op.kind = TokenKind(
			i32(be.op.kind) -
			(i32(TokenKind.Token_AddEq) - i32(TokenKind.Token_Add)),
		)
		// NOTE(bill): Only use the first one will be used
		be.left = as.lhs[0]
		be.right = as.rhs[0]
		check_expr(ctx, &lhs, as.lhs[0])
		check_binary_expr(ctx, &rhs, binary_expr, nil, true)
		if rhs.mode != .Addressing_Invalid {
			be.op.string = be.op.string[:len(be.op.string) - 1]
			rhs.expr = binary_expr
			check_assignment_variable(ctx, &lhs, &rhs, "assignment operation")
		}
	}
}
check_if_stmt :: proc(ctx: ^CheckerContext, node: ^Ast, mod_flags: u32) {
	assert(node.kind == .Ast_IfStmt)
	is := &node.IfStmt
	check_open_scope(ctx, node)
	check_label(ctx, is.label, node)
	if is.init != nil {check_stmt(ctx, is.init, 0)}
	operand := Operand {
		mode = .Addressing_Invalid,
	}
	check_expr(ctx, &operand, is.cond)
	if operand.mode != .Addressing_Invalid && !is_type_boolean(operand.type) {
		error(is.cond, "Non-boolean condition in 'if' statement")
	}
	check_stmt(ctx, is.body, mod_flags)
	if is.else_stmt != nil {
		#partial switch is.else_stmt.kind {
		case .Ast_IfStmt, .Ast_BlockStmt:
			check_stmt(ctx, is.else_stmt, mod_flags)
		case:
			error(is.else_stmt, "Invalid 'else' statement in 'if' statement")
		}
	}
	check_close_scope(ctx)
}

// returning stack memory made by the returned expression itself, where the escape analysis is disabled
check_unsafe_return :: proc(o: Operand, type: ^Type, expr: ^Ast) {
	unsafe_return_error :: proc(
		o: Operand,
		msg: string,
		extra_type: ^Type = nil,
	) {
		s := expr_to_string(o.expr)
		if extra_type != nil {
			t := type_to_string(extra_type)
			error(
				o.expr,
				"It is unsafe to return %s ('%s') of type ('%s') from a procedure, as it uses the current stack frame's memory",
				msg,
				strings.to_string(s),
				strings.to_string(t),
			)
			gb_string_free(t)
		} else {
			error(
				o.expr,
				"It is unsafe to return %s ('%s') from a procedure, as it uses the current stack frame's memory",
				msg,
				strings.to_string(s),
			)
		}
		gb_string_free(s)
	}
	if type == nil || expr == nil {return}
	if expr.kind == .Ast_CompoundLit && is_type_slice(type) {
		cl := &expr.CompoundLit
		if len(cl.elems) == 0 {return}
		unsafe_return_error(o, "a compound literal of a slice")
	} else if expr.kind == .Ast_UnaryExpr &&
	   expr.UnaryExpr.op.kind == .Token_And {
		x := unparen_expr(expr.UnaryExpr.expr)
		e := entity_of_node(x)
		if is_entity_local_variable(e) {
			unsafe_return_error(o, "the address of a local variable")
		} else if x.kind == .Ast_CompoundLit {
			unsafe_return_error(o, "the address of a compound literal")
		} else if x.kind == .Ast_IndexExpr {
			f := entity_of_node(x.IndexExpr.expr)
			if f != nil && (is_type_array_like(f.type) || is_type_matrix(f.type)) {
				if is_entity_local_variable(
					f,
				) {unsafe_return_error(o, "the address of an indexed variable", f.type)}
			}
		} else if x.kind == .Ast_MatrixIndexExpr {
			f := entity_of_node(x.MatrixIndexExpr.expr)
			if f != nil && (is_type_matrix(f.type) && is_entity_local_variable(f)) {
				unsafe_return_error(o, "the address of an indexed variable", f.type)
			}
		}
	} else if expr.kind == .Ast_SliceExpr {
		x := unparen_expr(expr.SliceExpr.expr)
		e := entity_of_node(x)
		if is_entity_local_variable(e) && is_type_array(e.type) {
			unsafe_return_error(o, "a slice of a local variable")
		} else if x.kind == .Ast_CompoundLit {
			unsafe_return_error(o, "a slice of a compound literal")
		}
	} else if o.mode == .Addressing_Constant && is_type_slice(type) {
		// Constant strings are loaded into read-only memory, so this is fine.
		if o.value.kind == .ExactValue_String ||
		   o.value.kind == .ExactValue_String16 {return}
		begin_error_block()
		defer end_error_block()
		unsafe_return_error(o, "a compound literal of a slice")
		error_line(
			"\tNote: A constant slice value will use the memory of the current stack frame\n",
		)
	} else if expr.kind == .Ast_CompoundLit {
		cl := &expr.CompoundLit
		for elem in cl.elems {
			if elem.kind == .Ast_FieldValue {
				fv := &elem.FieldValue
				e := entity_of_node(fv.field)
				if e != nil {check_unsafe_return(o, e.type, fv.value)}
			}
		}
	}
}
check_return_stmt :: proc(ctx: ^CheckerContext, node: ^Ast) {
	assert(node.kind == .Ast_ReturnStmt)
	rs := &node.ReturnStmt
	assert(ctx.curr_proc_sig != nil)
	if ctx.in_defer {
		error(rs.token, "'return' cannot be used within a defer statement")
		return
	}
	proc_type := ctx.curr_proc_sig
	assert(proc_type != nil)
	assert(proc_type.kind == .Type_Proc)
	pt := &proc_type.Proc
	if pt.diverging {
		error(rs.token, "Diverging procedures may not return")
		return
	}
	result_entities: [^]^Entity
	result_count := 0
	has_named_results := pt.has_named_results
	if pt.results != nil {
		result_entities = raw_data(proc_type.Proc.results.Tuple.variables)
		result_count = len(proc_type.Proc.results.Tuple.variables)
	}
	operands := make(
		[dynamic]Operand,
		0,
		2 * len(rs.results),
		temporary_allocator(),
	)
	defer delete(operands)
	check_unpack_arguments(
		ctx,
		result_entities,
		result_count,
		&operands,
		rs.results,
		UnpackFlag_AllowOk,
	)
	if result_count == 0 && len(rs.results) > 0 {
		error(rs.results[0], "No return values expected")
	} else if has_named_results && len(operands) == 0 {
		// Okay
	} else if len(operands) != result_count {
		// Ignore error message as it has most likely already been reported
		if all_operands_valid(operands) {
			if len(operands) == 1 {
				t := type_to_string(operands[0].type)
				error(
					node,
					"Expected %d return values, got %d (%s)",
					result_count,
					len(operands),
					strings.to_string(t),
				)
				gb_string_free(t)
			} else {
				error(
					node,
					"Expected %d return values, got %d",
					result_count,
					len(operands),
				)
			}
		}
	} else {
		for i in 0 ..< result_count {
			e := pt.results.Tuple.variables[i]
			o := &operands[i]
			check_assignment(ctx, o, e.type, "return statement")
			if is_type_untyped(
				o.type,
			) {update_untyped_expr_type(ctx, o.expr, e.type, true)}
		}
	}
	if ast_file_analysis(Ast_file(node), AnalysisFlag_Escape) {return}
	for &o in operands {
		if o.expr == nil {continue}
		expr := unparen_expr(o.expr)
		for expr.kind == .Ast_CallExpr &&
		    expr.CallExpr.proc_.tav.mode == .Addressing_Type {
			if len(expr.CallExpr.args) != 1 {break}
			arg := expr.CallExpr.args[0]
			if arg.kind == .Ast_FieldValue ||
			   !are_types_identical(arg.tav.type, expr.tav.type) {break}
			expr = unparen_expr(arg)
		}
		check_unsafe_return(o, o.type, expr)
	}
}
check_for_stmt :: proc(ctx: ^CheckerContext, node: ^Ast, mod_flags: u32) {
	assert(node.kind == .Ast_ForStmt)
	fs := &node.ForStmt
	mod_flags := mod_flags | Stmt_BreakAllowed | Stmt_ContinueAllowed
	check_open_scope(ctx, node)
	check_label(ctx, fs.label, node)
	if fs.init != nil {check_stmt(ctx, fs.init, 0)}
	if fs.cond != nil {
		o := Operand {
			mode = .Addressing_Invalid,
		}
		check_expr(ctx, &o, fs.cond)
		if o.mode != .Addressing_Invalid && !is_type_boolean(o.type) {
			error(fs.cond, "Non-boolean condition in 'for' statement")
		} else {
			cond := unparen_expr(o.expr)
			if cond != nil &&
			   cond.kind == .Ast_BinaryExpr &&
			   cond.BinaryExpr.left != nil &&
			   cond.BinaryExpr.right != nil &&
			   cond.BinaryExpr.op.kind == .Token_GtEq &&
			   type_of_expr(cond.BinaryExpr.left) != nil &&
			   is_type_unsigned(type_of_expr(cond.BinaryExpr.left)) &&
			   AstTypeAndValue_value(&cond.BinaryExpr.right.tav).kind ==
				   .ExactValue_Integer &&
			   is_exact_value_zero(
				   AstTypeAndValue_value(&cond.BinaryExpr.right.tav),
			   ) {
				warning(
					cond,
					"Expression is always true since unsigned numbers are always >= 0",
				)
			} else if cond != nil &&
			   cond.kind == .Ast_BinaryExpr &&
			   cond.BinaryExpr.left != nil &&
			   cond.BinaryExpr.right != nil &&
			   cond.BinaryExpr.op.kind == .Token_LtEq &&
			   type_of_expr(cond.BinaryExpr.right) != nil &&
			   is_type_unsigned(type_of_expr(cond.BinaryExpr.right)) &&
			   AstTypeAndValue_value(&cond.BinaryExpr.left.tav).kind ==
				   .ExactValue_Integer &&
			   is_exact_value_zero(
				   AstTypeAndValue_value(&cond.BinaryExpr.left.tav),
			   ) {
				warning(
					cond,
					"Expression is always true since unsigned numbers are always >= 0",
				)
			}
		}
	}
	if fs.post != nil {
		check_stmt(ctx, fs.post, 0)
		if fs.post.kind != .Ast_AssignStmt {
			error(
				fs.post,
				"'for' statement post statement must be a simple statement",
			)
		}
	}
	check_stmt(ctx, fs.body, mod_flags)
	check_close_scope(ctx)
}
check_stmt_internal :: proc(ctx: ^CheckerContext, node: ^Ast, flags: u32) {
	mod_flags := flags &~ Stmt_FallthroughAllowed
	#partial switch node.kind {
	case .Ast_EmptyStmt, .Ast_BadStmt, .Ast_BadDecl:
	case .Ast_ExprStmt:
		check_expr_stmt(ctx, node)
	case .Ast_AssignStmt:
		check_assign_stmt(ctx, node)
	case .Ast_BlockStmt:
		bs := &node.BlockStmt
		check_open_scope(ctx, node)
		check_label(ctx, bs.label, node)
		check_stmt_list(ctx, bs.stmts[:], flags)
		check_block_stmt_for_errors(ctx, node)
		check_close_scope(ctx)
	case .Ast_IfStmt:
		check_if_stmt(ctx, node, mod_flags)
	case .Ast_WhenStmt:
		ws := &node.WhenStmt
		check_when_stmt(ctx, ws, flags)
	case .Ast_ReturnStmt:
		check_return_stmt(ctx, node)
	case .Ast_ForStmt:
		check_for_stmt(ctx, node, mod_flags)
	case .Ast_RangeStmt:
		check_range_stmt(ctx, node, mod_flags)
	case .Ast_UnrollRangeStmt:
		check_unroll_range_stmt(ctx, node, mod_flags)
	case .Ast_SwitchStmt:
		check_switch_stmt(ctx, node, mod_flags)
	case .Ast_TypeSwitchStmt:
		check_type_switch_stmt(ctx, node, mod_flags)
	case .Ast_DeferStmt:
		ds := &node.DeferStmt
		if is_ast_decl(ds.stmt) {
			error(ds.token, "You cannot defer a declaration")
		} else {
			out_in_defer := ctx.in_defer
			ctx.in_defer = true
			check_stmt(ctx, ds.stmt, 0)
			ctx.in_defer = out_in_defer
			if ctx.decl != nil && ctx.decl.proc_ != nil {
				ctx.decl.proc_.defer_used += 1
			}

			// NOTE(bill): Handling errors/warnings

			stmt := ds.stmt
			original_stmt := stmt
			if stmt.kind == .Ast_BlockStmt && len(stmt.BlockStmt.stmts) == 0 {
				break // empty defer statement
			}
			is_singular := true
			for is_singular && stmt.kind == .Ast_BlockStmt {
				inner_stmt: ^Ast
				for s in stmt.BlockStmt.stmts {
					if s.kind == .Ast_EmptyStmt {
						continue
					}
					if inner_stmt != nil {
						is_singular = false
						break
					}
					inner_stmt = s
				}
				if inner_stmt != nil {
					stmt = inner_stmt
				}
			}
			if !is_singular {
				stmt = original_stmt
			}
			#partial switch stmt.kind {
			case .Ast_AssignStmt:
				as := &stmt.AssignStmt
				if as.op.kind != .Token_Eq {
					break
				}
				for lhs in as.lhs {
					e := entity_of_node(lhs)
					if e != nil && (sync.atomic_load(&e.flags) & EntityFlag_Result) != 0 {
						error(
							lhs,
							"Assignments to named return values within 'defer' will not affect the value that is returned",
						)
					}
				}
			}
		}
	case .Ast_BranchStmt:
		bs := &node.BranchStmt
		token := bs.token
		#partial switch token.kind {
		case .Token_break:
			if (flags & Stmt_BreakAllowed) == 0 && bs.label == nil {
				error(
					token,
					"'break' only allowed in non-inline loops or 'switch' statements",
				)
			}
		case .Token_continue:
			if (flags & Stmt_ContinueAllowed) == 0 && bs.label == nil {
				error(token, "'continue' only allowed in non-inline loops")
			}
		case .Token_fallthrough:
			if (flags & Stmt_FallthroughAllowed) == 0 {
				if (flags & Stmt_TypeSwitch) != 0 {
					error(
						token,
						"'fallthrough' statement not allowed within a type switch statement",
					)
				} else {
					error(
						token,
						"'fallthrough' statement in illegal position, expected at the end of a 'case' block",
					)
				}
			} else if bs.label != nil {
				error(token, "'fallthrough' cannot have a label")
			}
		case:
			error(token, "Invalid AST: Branch Statement '%s'", token.string)
		}
		if bs.label != nil {
			if bs.label.kind != .Ast_Ident {
				error(
					bs.label,
					"A branch statement's label name must be an identifier",
				)
				return
			}
			ident := bs.label
			name := ident.Ident.token.string
			o: Operand
			e := check_ident(ctx, &o, ident, nil, nil, false)
			if e == nil {
				error(ident, "Undeclared label name: %s", name)
				return
			}
			add_entity_use(ctx, ident, e)
			if e.kind != .Entity_Label {
				error(ident, "'%s' is not a label", name)
				return
			}
			parent := e.Label.parent
			assert(parent != nil)
			#partial switch parent.kind {
			case .Ast_BlockStmt, .Ast_IfStmt, .Ast_SwitchStmt, .Ast_TypeSwitchStmt:
				if token.kind != .Token_break {
					error(
						bs.label,
						"Label '%s' can only be used with 'break'",
						e.token.string,
					)
				}
			case .Ast_RangeStmt, .Ast_ForStmt:
				if token.kind != .Token_break && token.kind != .Token_continue {
					error(
						bs.label,
						"Label '%s' can only be used with 'break' and 'continue'",
						e.token.string,
					)
				}
			}
			if ctx.in_defer {
				error(
					bs.label,
					"A labelled '%s' cannot be used within a 'defer'",
					token.string,
				)
			}
		}
	case .Ast_UsingStmt:
		us := &node.UsingStmt
		if len(us.list) == 0 {
			error(us.token, "Empty 'using' list")
			return
		}
		feature_flags := check_feature_flags(ctx, node)
		if (feature_flags & OptInFeatureFlag_UsingStmt) == 0 {
			begin_error_block()
			defer end_error_block()
			error(
				node,
				"'using' has been disallowed as it is considered bad practice to use as a statement outside of immediate refactoring",
			)
			error_line(
				"\tIf you do require it for refactoring purposes or legacy code, it can be enabled on a per-file basis with '#+feature using-stmt'\n",
			)
		}
		for expr_ in us.list {
			expr := unparen_expr(expr_)
			e: ^Entity
			is_selector := false
			o: Operand
			#partial switch expr.kind {
			case .Ast_Ident:
				e = check_ident(ctx, &o, expr, nil, nil, true)
			case .Ast_SelectorExpr:
				e = check_selector(ctx, &o, expr, nil)
				is_selector = true
			case .Ast_Implicit:
				error(us.token, "'using' applied to an implicit value")
				continue
			case:
				error(
					us.token,
					"'using' can only be applied to an entity, got %s",
					ast_strings[expr.kind],
				)
				continue
			}
			if !check_using_stmt_entity(ctx, us, expr, is_selector, e) {
				return
			}
		}
	case .Ast_ForeignBlockDecl:
		fb := &node.ForeignBlockDecl
		foreign_library := fb.foreign_library
		c := ctx^
		if foreign_library.kind != .Ast_Ident {
			error(foreign_library, "foreign library name must be an identifier")
		} else {
			c.foreign_context.curr_library = foreign_library
			c.foreign_context.default_cc = .ProcCC_CDecl
		}
		foreign_block_decl_attribute_ := DeclAttributeProc(
			foreign_block_decl_attribute,
		)
		check_decl_attributes(
			&c,
			fb.attributes,
			&foreign_block_decl_attribute_,
			nil,
		)
		if fb.body.kind != .Ast_BlockStmt {
			fmt.panicf(
				"expected '%s' got '%s'",
				ast_strings[Ast_BlockStmt],
				ast_strings[fb.body.kind],
			)
		}
		block := &fb.body.BlockStmt
		for decl in block.stmts {
			if decl.kind == .Ast_ValueDecl && decl.ValueDecl.is_mutable {
				check_stmt(&c, decl, flags)
			}
		}
	case .Ast_ValueDecl:
		check_value_decl_stmt(ctx, node, mod_flags)
	}
}

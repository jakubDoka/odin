package checker

import "core:fmt"
import "core:strings"
import "core:sync"

// gb_internal AsmRegClass check_asm_reg_class_from_type(Type *type)
check_asm_reg_class_from_type :: proc(type: ^Type) -> AsmRegClass {
	if is_type_integer(type) {
		return AsmRegClass_Integer
	}
	if is_type_float(type) {
		return AsmRegClass_Float
	}
	if is_type_boolean(type) {
		return AsmRegClass_Integer
	}
	if is_type_internally_pointer_like(type) {
		return AsmRegClass_Integer
	}
	if is_type_simd_vector(type) {
		return AsmRegClass_Vector
	}
	return AsmRegClass_Unknown
}

// gb_internal bool is_valid_asm_parameter_type(Type *type)
is_valid_asm_parameter_type :: proc(type: ^Type) -> bool {
	if is_type_integer(type) && type_size_of(type) > 8 {
		return false // NOTE(bill): do not allow 128-bit integers
	}
	return check_asm_reg_class_from_type(type) != AsmRegClass_Unknown
}

// gb_internal bool check_asm_parameter_type(Ast *node, Type *type)
check_asm_parameter_type :: proc(node: ^Ast, type: ^Type) -> bool {
	if is_valid_asm_parameter_type(type) {
		return true
	}
	s := type_to_string(type)
	error(
		node,
		"Invalid type for an asm template. It must be an integer, float, boolean, pointer, multi-pointer, or #simd vector, got '%s'",
		strings.to_string(s),
	)
	gb_string_free(s)
	return false
}

// gb_internal void check_asm_redeclaration_error(Token name, Entity *found)
check_asm_redeclaration_error :: proc(name: Token, found: ^Entity) {
	error(
		name,
		"Redeclaration of '%s' in this scope\n\tat %s",
		name.string,
		token_pos_to_string(found.token.pos),
	)
}

// gb_internal Type *check_asm_template_signature_params(CheckerContext *ctx, Scope *scope, Ast *_params, bool input_parameters, Array<AsmTemplateEntityDecl> *asm_template_entity_decls)
check_asm_template_signature_params :: proc(
	ctx: ^CheckerContext,
	scope: ^Scope,
	_params: ^Ast,
	input_parameters: bool,
	asm_template_entity_decls: ^[dynamic]AsmTemplateEntityDecl,
) -> ^Type {
	tuple := alloc_type_tuple()
	if _params == nil {
		return tuple
	}
	fmt.assertf(
		_params.kind == Ast_FieldList,
		"expected '%s' got '%s'",
		ast_strings[Ast_FieldList],
		ast_strings[_params.kind],
	)
	field_list := &_params.FieldList
	params := field_list.list

	variables: [dynamic]^Entity
	variables.allocator = heap_allocator()

	param_index: i32 = 0
	for param in params {
		fmt.assertf(
			param.kind == Ast_Field,
			"expected '%s' got '%s'",
			ast_strings[Ast_Field],
			ast_strings[param.kind],
		)
		field := &param.Field

		prev := ctx.allow_polymorphic_types
		ctx.allow_polymorphic_types = false
		type := check_type(ctx, field.type)
		ctx.allow_polymorphic_types = prev

		if !check_asm_parameter_type(field.type, type) {
			continue
		}

		for j in 0 ..< len(field.names) {
			name := field.names[j]

			is_poly_name := false

			#partial switch name.kind {
			case Ast_Ident:
			case Ast_PolyType:
				assert(name.PolyType.specialization == nil)
				is_poly_name = true
				name = name.PolyType.type
			}

			if !ast_node_expect(name, Ast_Ident) {
				continue
			}

			if is_blank_ident(name) {
				error(name, "All parameters must have a name in an asm template")
				continue
			}
			name_token := name.Ident.token

			entity := alloc_entity_param(
				scope,
				name_token,
				type,
				false,
				/*is_value*/
				true,
			)
			if is_poly_name {
				sync.atomic_or(&entity.flags, EntityFlag_PolyConst)
				if is_type_internally_pointer_like(type) {
					error(
						name,
						"Parameters with a pointer-like type cannot be used as $ immediates",
					)
				}
			}

			found := scope_insert(scope, entity)
			if found != nil {
				check_asm_redeclaration_error(name_token, found)
				continue
			}
			append(&variables, entity)

			ed := asm_template_entity_decl_default(entity)
			if is_poly_name {
				ed.kind = AsmTemplateEntityDecl_Immediate
			}
			if input_parameters {
				ed.param_group = AsmTemplateEntityDeclParamGroup_Input
				ed.param_index = param_index
				param_index += 1
				ed.result_index = -1
			} else {
				ed.param_group = AsmTemplateEntityDeclParamGroup_Output
				ed.param_index = -1
				ed.result_index = param_index
				param_index += 1
			}

			ed.total_index = i32(len(asm_template_entity_decls^))
			append(asm_template_entity_decls, ed)
		}
	}

	tuple.Tuple.variables = variables[:]

	return tuple
}

// gb_internal bool check_asm_template_signature(CheckerContext *ctx, Entity *entity, DeclInfo *d)
check_asm_template_signature :: proc(
	ctx: ^CheckerContext,
	entity: ^Entity,
	d: ^DeclInfo,
) -> bool {
	assert(entity.kind == Entity_AsmTemplate)
	ate := &entity.AsmTemplate

	fmt.assertf(
		d.init_expr.kind == Ast_AsmTemplate,
		"expected '%s' got '%s'",
		ast_strings[Ast_AsmTemplate],
		ast_strings[d.init_expr.kind],
	)
	at := &d.init_expr.AsmTemplate

	assert(at.signature != nil)
	if at.signature.kind != Ast_ProcType {
		error(
			at.signature,
			"Expected a valid signature, got %s",
			ast_strings[at.signature.kind],
		)
		entity.type = t_invalid
		return false
	}
	pt := &at.signature.ProcType

	ate.param_scope = create_scope(ctx.info, ctx.scope)
	ate.label_scope = create_scope(ctx.info, ctx.scope)

	ate.decls.allocator = heap_allocator()

	params := check_asm_template_signature_params(
		ctx,
		ate.param_scope,
		pt.params,
		true,
		&ate.decls,
	)
	results := check_asm_template_signature_params(
		ctx,
		ate.param_scope,
		pt.results,
		false,
		&ate.decls,
	)

	type := alloc_type_proc(
		ate.param_scope,
		params,
		len(params.Tuple.variables),
		results,
		len(results.Tuple.variables),
		false,
		pt.calling_convention,
	)
	type.Proc.diverging = pt.diverging
	if !type.Proc.diverging && len(results.Tuple.variables) != 0 {
		// always require the results of `asm` templates
		type.Proc.require_results = true
	}
	entity.type = type
	ate.proc_type = type

	ac := make_attribute_context("", "")
	proc_decl_attribute_ := DeclAttributeProc(proc_decl_attribute)
	check_decl_attributes(ctx, d.attributes, &proc_decl_attribute_, &ac)
	check_target_feature_attributes(&ac, entity, type)
	return true
}

// gb_internal void check_asm_template_from_entity(CheckerContext *c, Entity *e, DeclInfo *d)
check_asm_template_from_entity :: proc(
	c: ^CheckerContext,
	e: ^Entity,
	d: ^DeclInfo,
) {
	assert(e.decl_info == d)
	if !check_asm_template_signature(c, e, d) {
		return
	}
	#partial switch build_context.metrics.arch {
	case TargetArch_amd64, TargetArch_riscv64, TargetArch_arm64:
		check_asm_template_body_later(c, e)
	case:
		error(e.token, "asm templates are not currently supported for this target")
	}
}

// gb_internal void check_asm_template_body_from_entity(CheckerContext *c, Entity *e)
check_asm_template_body_from_entity :: proc(c: ^CheckerContext, e: ^Entity) {
	assert(e.kind == Entity_AsmTemplate)
	assert(build_context.export_semantics_format != SemanticsFormat_Invalid)
	d := e.decl_info
	assert(d != nil)

	at := &e.AsmTemplate.node.AsmTemplate
	if at.anonymous_entity != nil && at.anonymous_entity != e {
		// NOTE(bill): the call it is in was checked again and only the entity it made last is used
		return
	}

	ctx := c^
	ctx.scope = d.scope
	ctx.decl = d

	param_scope := e.AsmTemplate.param_scope
	for spec_ in at.specs {
		assert(spec_.kind == Ast_AsmSpec)
		spec := &spec_.AsmSpec
		name := spec.name
		assert(name.kind == Ast_Ident)
		i := &name.Ident

		input := scope_lookup_current(param_scope, i.interned, i.hash)
		add_entity_use(&ctx, name, input)
		if value := spec.value; value != nil && value.kind == Ast_Ident {
			v := &value.Ident
			other_scratch := scope_lookup_current(param_scope, v.interned, v.hash)
			if other_scratch != nil {
				add_entity_use(&ctx, value, other_scratch)
			} else {
				error(value, "Undefined parameter declaration '%s'", v.token.string)
			}
		}

		if spec.tied_name == nil && spec.type != nil {
			type := check_type(&ctx, spec.type)
			if !is_valid_asm_parameter_type(type) {
				continue
			}
			scratch := alloc_entity_param(param_scope, i.token, type, false, true)
			sync.atomic_or(&scratch.flags, EntityFlag_Used)
			if found := scope_insert(param_scope, scratch); found != nil {
				check_asm_redeclaration_error(i.token, found)
			}
		} else if input == nil {
			error(name, "Undefined parameter declaration '%s'", i.token.string)
		} else if tied := spec.tied_name; tied != nil {
			assert(tied.kind == Ast_Ident)
			t := &tied.Ident
			if scope_lookup_current(param_scope, t.interned, t.hash) == nil {
				error(name, "Undefined parameter declaration '%s'", i.token.string)
			}
		}
	}

	label_scope := e.AsmTemplate.label_scope
	for instruction in at.instructions {
		if instruction.kind != Ast_AsmLabelDecl {
			continue
		}
		name := instruction.AsmLabelDecl.name
		assert(name.kind == Ast_Ident)
		i := &name.Ident
		if is_blank_ident(name) {
			error(name, "Asm label definition cannot be '_'")
			continue
		}
		label := alloc_entity_label(label_scope, i.token, nil, instruction, nil)
		if found := scope_insert(label_scope, label); found != nil {
			error(
				name,
				"Redeclaration of the label '%s' in this scope\n\tat %s",
				i.token.string,
				token_pos_to_string(found.token.pos),
			)
			continue
		}
		sync.atomic_store(&i.entity, label)
	}

	for instruction in at.instructions {
		operands: []^Ast
		#partial switch instruction.kind {
		case Ast_AsmInstruction:
			operands = instruction.AsmInstruction.operands
		case Ast_AsmDirective:
			dir := &instruction.AsmDirective
			switch dir.name.string {
			case "byte":
				operands = dir.operands
			case "align", "skip", "nop":
				if len(dir.operands) == 1 {
					operands = dir.operands
				}
			}
		}
		for operand in operands {
			bind_asm_operand(&ctx, e, operand, true)
		}
	}
	add_deps_from_child_to_parent(d)
}

bind_asm_operand :: proc(
	ctx: ^CheckerContext,
	entity: ^Entity,
	expr: ^Ast,
	allow_memory_operands: bool,
) {
	ate := &entity.AsmTemplate
	#partial switch expr.kind {
	case Ast_UnaryExpr, Ast_ParenExpr, Ast_SelectorExpr:
		operand: Operand
		check_expr(ctx, &operand, expr)
	case Ast_Ident:
		i := &expr.Ident
		found := scope_lookup_current(ate.param_scope, i.interned, i.hash)
		if found != nil {
			// A bare parameter operand has an entity but does not emit a semantic use.
			sync.atomic_store(&i.entity, found)
			return
		}

		found = scope_lookup(ate.param_scope.parent, i.interned, i.hash)
		if found == nil {
			error(expr, "Undeclared asm parameter or constant '%s'", i.token.string)
			return
		}
		found = resolve_alias_entity(ctx, found, nil)
		#partial switch found.kind {
		case Entity_Constant, Entity_Procedure, Entity_ProcGroup:
			assert(ctx.scope == ate.param_scope.parent)
			operand: Operand
			check_ident(ctx, &operand, expr, nil, nil, false)
			if found.kind != Entity_Constant {
				sync.atomic_store(&i.entity, found)
			}
		}
	case Ast_AsmMemoryOperand:
		if !allow_memory_operands {
			return
		}
		mem := &expr.AsmMemoryOperand
		if mem.segment_override != nil {
			bind_asm_operand(ctx, entity, mem.segment_override, false)
		}
		for term_ in mem.terms {
			assert(term_.kind == Ast_AsmMemoryTerm)
			term := &term_.AsmMemoryTerm
			bind_asm_operand(ctx, entity, term.operand, false)
			if term.scale != nil {
				bind_asm_operand(ctx, entity, term.scale, false)
			}
		}
		if mem.type != nil {
			check_type(ctx, mem.type)
		}
	case Ast_AsmLabelDecl:
		name := expr.AsmLabelDecl.name
		assert(name.kind == Ast_Ident)
		i := &name.Ident
		found := scope_lookup_current(ate.label_scope, i.interned, i.hash)
		if found == nil {
			error(expr, "Undeclared asm label '.%s'", i.token.string)
			return
		}
		add_entity_use(ctx, name, found)
	case Ast_IndexExpr:
		if allow_memory_operands {
			bind_asm_operand(ctx, entity, expr.IndexExpr.expr, false)
			bind_asm_operand(ctx, entity, expr.IndexExpr.index, false)
		}
	case Ast_BinaryExpr:
		if build_context.metrics.arch == TargetArch_arm64 {
			#partial switch expr.BinaryExpr.op.kind {
			case Token_Shl, Token_Shr, Token_Mul:
				bind_asm_operand(ctx, entity, expr.BinaryExpr.left, false)
				bind_asm_operand(ctx, entity, expr.BinaryExpr.right, false)
			}
		}
	}
}

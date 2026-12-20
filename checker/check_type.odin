package checker

import "core:fmt"
import "core:strings"
import "core:sync"

populate_using_array_index :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	field: ^AstField,
	t: ^Type,
	name: string,
	idx: i32,
) {
	t := base_type(t)
	assert(t.kind == Type_Array)
	interned := string_interner_insert(name)

	e := scope_lookup_current(ctx.scope, interned)
	if e != nil {
		str: gbString
		defer gb_string_free(str)
		if node != nil {
			str = expr_to_string(node)
		}
		if str.buf != nil {
			error(
				e.token,
				"'%s' is already declared in '%s'",
				name,
				strings.to_string(str),
			)
		} else {
			error(e.token, "'%s' is already declared", name)
		}
	} else {
		tok := make_token_ident(name)
		if field != nil {
			if len(field.names) > 0 {
				tok.pos = ast_token(field.names[0]).pos
			} else {
				tok.pos = ast_token(field.type).pos
			}
		}
		f := alloc_entity_array_elem(nil, tok, t.Array.elem, idx)
		add_entity(ctx, ctx.scope, nil, f)
	}
}
populate_using_entity_scope_field :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	parent_field: ^AstField,
	original_type: ^Type,
	level: int,
	field_entity: ^Entity,
) {
	assert(field_entity.kind == Entity_Variable)
	name := field_entity.token.string
	interned := entity_interned_name(field_entity)
	e := scope_lookup_current(ctx.scope, interned)
	if e != nil && name != "_" {
		ot := type_to_string(original_type)
		// TODO(bill): Better type error
		if node != nil {
			str := expr_to_string(node)
			error(
				e.token,
				"'%s' is already declared in '%s', through 'using' from '%s'",
				name,
				strings.to_string(str),
				strings.to_string(ot),
			)
			gb_string_free(str)
		} else {
			error(
				e.token,
				"'%s' is already declared, through 'using' from '%s'",
				name,
				strings.to_string(ot),
			)
		}
		gb_string_free(ot)
	} else {
		add_entity(ctx, ctx.scope, nil, field_entity)
		if sync.atomic_load(&field_entity.flags) & EntityFlag_Using != 0 {
			populate_using_entity_scope(
				ctx,
				node,
				parent_field,
				field_entity.type,
				level + 1,
			)
		}
	}
}
populate_using_entity_scope :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	field: ^AstField,
	t: ^Type,
	level: int,
) {
	if t == nil {
		return
	}
	original_type := t
	t := base_type(type_deref(t))
	// Promote through a constrained generic (`$P/Spec`) using its specialization's member layout.
	if t.kind == Type_Generic && t.Generic.specialized != nil {
		t = base_type(t.Generic.specialized)
	}
	if t.kind == Type_Struct {
		for f in t.Struct.fields {
			populate_using_entity_scope_field(
				ctx,
				node,
				field,
				original_type,
				level,
				f,
			)
		}
	} else if t.kind == Type_BitField {
		for f in t.BitField.fields {
			populate_using_entity_scope_field(
				ctx,
				node,
				field,
				original_type,
				level,
				f,
			)
		}
	} else if t.kind == Type_Array && t.Array.count <= 4 {
		switch t.Array.count {
		case 4:
			populate_using_array_index(ctx, node, field, t, "w", 3)
			populate_using_array_index(ctx, node, field, t, "a", 3)
			/*fallthrough*/
			fallthrough
		case 3:
			populate_using_array_index(ctx, node, field, t, "z", 2)
			populate_using_array_index(ctx, node, field, t, "b", 2)
			/*fallthrough*/
			fallthrough
		case 2:
			populate_using_array_index(ctx, node, field, t, "y", 1)
			populate_using_array_index(ctx, node, field, t, "g", 1)
			/*fallthrough*/
			fallthrough
		case 1:
			populate_using_array_index(ctx, node, field, t, "x", 0)
			populate_using_array_index(ctx, node, field, t, "r", 0)
			/*fallthrough*/
			fallthrough
		case:
		}
	}
}
does_field_type_allow_using :: proc(t: ^Type) -> bool {
	t := base_type(t)
	// A constrained generic field (`$P/Spec`) carries its member layout in the specialization, so
	// `using`/`#subtype` can promote through it even though the generic itself is not yet concrete.
	if t.kind == Type_Generic && t.Generic.specialized != nil {
		t = base_type(t.Generic.specialized)
	}
	if is_type_struct(t) {
		return true
	} else if is_type_array(t) {
		return t.Array.count <= 4
	} else if is_type_bit_field(t) {
		return true
	}
	return false
}
check_record_member_type_polymorphism :: proc(
	ctx: ^CheckerContext,
	type_expr: ^Ast,
	type: ^Type,
	errors_before: i64,
) -> ^Type {
	if ctx.allow_polymorphic_types || !is_type_polymorphic(type) {
		return type
	}
	if error_thread_count() == errors_before {
		record := find_polymorphic_record_unspecialized(type)
		if record != nil {
			str := type_to_string(record)
			error(
				type_expr,
				"Invalid use of a non-specialized polymorphic type '%s'",
				strings.to_string(str),
			)
			gb_string_free(str)
		} else {
			str := type_to_string(type)
			error(
				type_expr,
				"Invalid use of a polymorphic type '%s'",
				strings.to_string(str),
			)
			gb_string_free(str)
		}
	}
	return t_invalid
}
check_struct_fields :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	fields: ^[]^Entity,
	tags: ^^string,
	params: []^Ast,
	init_field_capacity: int,
	struct_type: ^Type,
	context_: string,
) {
	assert(node.kind == Ast_StructType)
	assert(struct_type.kind == Type_Struct)

	variable_count := 0
	for i := 0; i < len(params); i += 1 {
		field := params[i]
		if ast_node_expect(field, Ast_Field) {
			f := &field.Field
			variable_count += max(len(f.names), 1)
		}
	}

	init_field_capacity := max(init_field_capacity, variable_count)
	fields_array := make(
		[dynamic]^Entity,
		0,
		init_field_capacity,
		permanent_allocator(),
	)
	tags_array := make(
		[dynamic]string,
		0,
		init_field_capacity,
		permanent_allocator(),
	)

	defer assert(len(fields_array) == init_field_capacity)

	// Allocate all at once
	entities_to_use := permanent_alloc_array(Entity, variable_count)
	entities_to_use_index := 0

	field_src_index: i32 = 0
	field_group_index: i32 = -1
	for i := 0; i < len(params); i += 1 {
		fields^ = fields_array[:]
		tags^ = cast(^string)raw_data(tags_array)
		param := params[i]
		if param.kind != Ast_Field {
			continue
		}
		field_group_index += 1

		p := &param.Field
		type_expr := p.type
		type: ^Type
		docs := p.docs
		comment := p.comment

		if type_expr != nil {
			field_errors_before := error_thread_count()
			type = check_type_expr(ctx, type_expr, nil)
			type = check_record_member_type_polymorphism(
				ctx,
				type_expr,
				type,
				field_errors_before,
			)
			if is_type_polymorphic(type) {
				// A field-level polymorphic type (e.g. `struct{x: $T}`) makes the struct polymorphic;
				// keep the field's generic type so it can be substituted, rather than rejecting it.
				struct_type.Struct.is_polymorphic = true
			}
		}
		if type == nil {
			error(params[i], "Invalid parameter type")
			type = t_invalid
		}
		if is_type_untyped(type) {
			if is_type_untyped_uninit(type) {
				error(params[i], "Cannot determine parameter type from ---")
			} else {
				error(params[i], "Cannot determine parameter type from a nil")
			}
			type = t_invalid
		}

		is_using := p.flags & FieldFlag_using != 0
		is_subtype := p.flags & FieldFlag_subtype != 0
		is_soa_split := p.flags & FieldFlag_soa_split != 0

		for j := 0; j < len(p.names); j += 1 {
			name := p.names[j]
			if !ast_node_expect2(name, Ast_Ident, Ast_PolyType) {
				continue
			}
			if name.kind == Ast_PolyType {
				name = name.PolyType.type
			}
			name_token := name.Ident.token

			// Entity *field = alloc_entity_field(ctx->scope, name_token, type, is_using, field_src_index);
			field := &entities_to_use[entities_to_use_index]
			entities_to_use_index += 1
			field.kind = Entity_Variable
			sync.atomic_store(&field.state, EntityState_Unresolved)
			field.scope = ctx.scope
			field.token = name_token
			field.type = type
			field.id = next_entity_id()
			if name_token.pos.file_id != 0 {
				field.file = thread_unsafe_get_ast_file_from_id(name_token.pos.file_id)
			}

			sync.atomic_store(&field.interned_name.value, name.Ident.interned.value)
			sync.atomic_store(&field.interned_name_hash, name.Ident.hash)

			sync.atomic_or(&field.flags, EntityFlag_Field)
			if is_using {sync.atomic_or(&field.flags, EntityFlag_Using)}
			field.Variable.field_index = field_src_index

			add_entity(ctx, ctx.scope, name, field)
			field.Variable.field_group_index = field_group_index
			if is_subtype {
				sync.atomic_or(&field.flags, EntityFlag_Subtype)
			}
			if is_soa_split {
				sync.atomic_or(&field.flags, EntityFlag_SoaSplit)
			}

			if j == 0 {
				field.Variable.docs = docs
			}
			if j + 1 == len(p.names) {
				field.Variable.comment = comment
			}

			append(&fields_array, field)
			tag := p.tag.string
			if len(tag) != 0 &&
			   unquote_string(permanent_allocator(), &tag, 0, tag[0] == '`') == 0 {
				error(p.tag, "Invalid string literal")
				tag = ""
			}
			append(&tags_array, tag)

			field_src_index += 1
		}

		if is_using && len(p.names) > 0 {
			first_type := fields_array[len(fields_array) - 1].type
			t := base_type(type_deref(first_type))

			if !does_field_type_allow_using(t) &&
			   len(p.names) >= 1 &&
			   p.names[0].kind == Ast_Ident {
				name_token := p.names[0].Ident.token
				type_str := type_to_string(first_type)
				error(
					name_token,
					"'using' cannot be applied to the field '%s' of type '%s'",
					name_token.string,
					strings.to_string(type_str),
				)
				gb_string_free(type_str)
				continue
			}

			populate_using_entity_scope(ctx, node, p, type, 1)
		}

		if is_subtype && len(p.names) > 0 {
			first_type := fields_array[len(fields_array) - 1].type
			t := base_type(type_deref(first_type))

			if !does_field_type_allow_using(t) &&
			   len(p.names) >= 1 &&
			   p.names[0].kind == Ast_Ident {
				name_token := p.names[0].Ident.token
				type_str := type_to_string(first_type)
				error(
					name_token,
					"'subtype' cannot be applied to the field '%s' of type '%s'",
					name_token.string,
					strings.to_string(type_str),
				)
				gb_string_free(type_str)
			}
		}

		if is_soa_split && len(p.names) > 0 && p.names[0].kind == Ast_Ident {
			name_token := p.names[0].Ident.token
			if struct_type.Struct.is_raw_union {
				error(
					name_token,
					"'#soa_split' cannot be applied to a field of a 'struct #raw_union'",
				)
			} else if !is_type_polymorphic(type) && !is_type_soa_splittable(type) {
				type_str := type_to_string(type)
				error(
					name_token,
					"'#soa_split' cannot be applied to the field '%s' of type '%s', expected a struct or an array of length 4 or below",
					name_token.string,
					strings.to_string(type_str),
				)
				gb_string_free(type_str)
			}
		}
	}

	fields^ = fields_array[:]
	tags^ = cast(^string)raw_data(tags_array)
}
check_custom_align :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	align_: ^i64,
	msg: cstring,
) -> bool {
	assert(align_ != nil)
	o: Operand
	check_expr(ctx, &o, node)
	if o.mode != Addressing_Constant {
		if o.mode != Addressing_Invalid {
			error(node, "#%s must be a constant", msg)
		}
		return false
	}

	type := base_type(o.type)
	if is_type_untyped(type) || is_type_integer(type) {
		if o.value.kind == ExactValue_Integer {
			v := o.value.value_integer
			if mp_count_bits(&v) > 60 {
				a := heap_allocator()
				str := big_int_to_string(a, &v)
				error(node, "#%s too large, %s", msg, str)
				delete(str, a)
				return false
			}
			align := big_int_to_i64(&v)
			if align < 1 || !is_power_of_two(align) {
				error(node, "#%s must be a power of 2, got %d", msg, align)
				return false
			}
			align_^ = align
			return true
		}
	}

	error(node, "#%s must be an integer", msg)
	return false
}
ensure_polymorphic_record_entity_has_gen_types :: proc(
	ctx: ^CheckerContext,
	original_type: ^Type,
) -> ^GenTypesData {
	found_gen_types: ^GenTypesData

	assert(original_type.kind == Type_Named)
	mutex_lock(&original_type.Named.gen_types_data_mutex)
	if original_type.Named.gen_types_data == nil {
		gen_types := permanent_alloc_item(GenTypesData)
		gen_types.types = make([dynamic]^Entity, heap_allocator())
		original_type.Named.gen_types_data = gen_types
	}
	found_gen_types = original_type.Named.gen_types_data

	mutex_unlock(&original_type.Named.gen_types_data_mutex)

	return found_gen_types
}
add_polymorphic_record_entity :: proc(
	ctx: ^CheckerContext,
	node: ^Ast,
	named_type: ^Type,
	original_type: ^Type,
) {
	assert(is_type_named(named_type))
	assert(original_type.kind == .Type_Named)
	a := heap_allocator()
	_ = a
	s := ctx.scope.parent
	pkg: ^AstPackage
	if original_type.Named.type_name != nil &&
	   original_type.Named.type_name.pkg != nil {
		pkg = original_type.Named.type_name.pkg
	}
	if pkg == nil {
		// NOTE(bill): if the `pkg` cannot be determined, default to the current context's pkg instead
		pkg = ctx.pkg
	}
	e: ^Entity
	{
		token := ast_token(node)
		token.kind = .Token_String
		token.string = named_type.Named.name
		token.flags |= u8(TokenFlag_Synthesized)
		node := ast_ident(nil, token)
		e = alloc_entity_type_name(s, token, named_type)
		sync.atomic_store(&e.state, EntityState_Resolved)
		// NOTE(bill): the generic's file as its token is not that of whichever instantiated it first
		e.file =
			original_type.Named.type_name.file if original_type.Named.type_name != nil && original_type.Named.type_name.file != nil else ctx.file
		e.pkg = pkg
		if original_type.Named.type_name != nil &&
		   (sync.atomic_load(&original_type.Named.type_name.flags) & EntityFlag_NotExported) != 0 {
			sync.atomic_or(&e.flags, EntityFlag_NotExported)}
		e.TypeName.original_type_for_parapoly = original_type
		e.decl_info = ctx.decl
		add_entity_use(ctx, node, e)
	}
	named_type.Named.type_name = e
	e.TypeName.objc_class_name =
		original_type.Named.type_name.TypeName.objc_class_name
	// TODO(bill): Is this even correct? Or should the metadata be copied?
	e.TypeName.objc_metadata =
		original_type.Named.type_name.TypeName.objc_metadata
	// NOTE: Do not add polymorphic specializations to gen_types.
	// Adding one here would just grow gen_types by one per check and make the linear lookups quadratic overall.
	if is_type_polymorphic(named_type) {
		return
	}
	found_gen_types := ensure_polymorphic_record_entity_has_gen_types(
		ctx,
		original_type,
	)
	sync.recursive_mutex_lock(&found_gen_types.mutex)
	defer sync.recursive_mutex_unlock(&found_gen_types.mutex)
	for prev in found_gen_types.types {
		if prev == e {return}
	}
	append(&found_gen_types.types, e)
}
check_constant_parameter_value :: proc(type: ^Type, expr: ^Ast) -> bool {
	if !is_type_constant_type(type) {
		str := type_to_string(type)
		defer gb_string_free(str)
		error(
			expr,
			"A parameter must be a valid constant type, got %s",
			strings.to_string(str),
		)
		return true
	}
	return false
}
check_record_polymorphic_params :: proc(
	ctx: ^CheckerContext,
	polymorphic_params: ^Ast,
	is_polymorphic_: ^bool,
	poly_operands: ^[dynamic]Operand,
) -> ^Type {
	polymorphic_params_type: ^Type
	assert(is_polymorphic_ != nil)
	if polymorphic_params == nil {
		if !is_polymorphic_^ {
			is_polymorphic_^ = polymorphic_params != nil && poly_operands == nil
		}
		return polymorphic_params_type
	}

	// bool is_variadic = false;
	// isize variadic_index = 0;
	// bool success = false;
	// isize specialization_count = 0;
	// polymorphic_params_type = check_get_params(ctx, ctx->scope, polymorphic_params, &is_variadic, &variadic_index, &success, &specialization_count, poly_operands);
	// if (success) {
	// 	return nullptr;
	// }

	can_check_fields := true
	assert(polymorphic_params.kind == .Ast_FieldList)
	field_list := &polymorphic_params.FieldList
	params := field_list.list
	if len(params) != 0 {
		variable_count := 0
		for field in params {
			if ast_node_expect(field, .Ast_Field) {
				f := &field.Field
				variable_count += max(len(f.names), 1)
			}
		}
		entities := make(
			[dynamic]^Entity,
			0,
			variable_count,
			permanent_allocator(),
		)
		field_group_index: i32 = -1
		for i in 0 ..< len(params) {
			param := params[i]
			if param.kind != .Ast_Field {continue}
			field_group_index += 1
			p := &param.Field
			type_expr := p.type
			default_value := unparen_expr(p.default_value)
			type: ^Type
			is_type_param := false
			is_type_polymorphic_type := false
			specialization: ^Type
			if type_expr == nil && default_value == nil {
				error(param, "Expected a type for this parameter")
				continue
			}
			if type_expr != nil {
				if type_expr.kind == .Ast_Ellipsis {
					type_expr = type_expr.Ellipsis.expr
					error(param, "A polymorphic parameter cannot be variadic")
				}
				if type_expr.kind == .Ast_TypeidType {
					is_type_param = true
					if type_expr.TypeidType.specialization != nil {
						s := type_expr.TypeidType.specialization
						specialization = check_type(ctx, s)
					}
					type = alloc_type_generic(
						ctx.scope,
						0,
						string_interner_insert(""),
						specialization,
					)
				} else {
					type = check_type(ctx, type_expr)
					if is_type_polymorphic(type) {is_type_polymorphic_type = true}
				}
			}
			param_value: ParameterValue
			if default_value != nil {
				out_type: ^Type
				param_value = handle_parameter_value(
					ctx,
					type,
					&out_type,
					default_value,
					false,
				)
				if type == nil && out_type != nil {type = out_type}
				if param_value.kind != .ParameterValue_Constant &&
				   param_value.kind != .ParameterValue_Nil {
					error(default_value, "Invalid parameter value")
					param_value = {}
				}
			}
			if type == nil {
				error(params[i], "Invalid parameter type")
				type = t_invalid
			}
			if is_type_untyped(type) {
				if is_type_untyped_uninit(type) {
					error(params[i], "Cannot determine parameter type from ---")
				} else {
					error(params[i], "Cannot determine parameter type from a nil")
				}
				type = t_invalid
			}
			if is_type_polymorphic_type && !is_type_proc(type) {
				str := type_to_string(type)
				error(
					params[i],
					"Parameter types cannot be polymorphic, got %s",
					strings.to_string(str),
				)
				gb_string_free(str)
				type = t_invalid
			}
			if !is_type_param && check_constant_parameter_value(type, params[i]) {
				// failed
			}
			scope := ctx.scope
			for j in 0 ..< len(p.names) {
				name := p.names[j]
				if !ast_node_expect2(name, .Ast_Ident, .Ast_PolyType) {continue}
				if name.kind == .Ast_PolyType {name = name.PolyType.type}
				e: ^Entity
				token := name.Ident.token
				if poly_operands != nil {
					operand: Operand
					operand.type = t_invalid
					if len(entities) < len(poly_operands^) {
						operand = poly_operands^[len(entities)]
					} else if param_value.kind != .ParameterValue_Invalid {
						operand.mode = .Addressing_Constant
						operand.value = param_value.value
					}
					if is_type_param {
						if is_type_polymorphic(base_type(operand.type)) {
							is_polymorphic_^ = true
							can_check_fields = false
						} else if specialization != nil &&
						   !subst_check_specialization(
								   ctx,
								   specialization,
								   operand.type,
								   true,
							   ) {
							if !ctx.no_polymorphic_errors {
								t := type_to_string(operand.type)
								s := type_to_string(specialization)
								error(
									operand.expr,
									"Cannot convert type '%s' to the specialization '%s'",
									strings.to_string(t),
									strings.to_string(s),
								)
								gb_string_free(s)
								gb_string_free(t)
							}
						}
						e = alloc_entity_type_name(scope, token, operand.type)
						e.TypeName.is_type_alias = true
						sync.atomic_or(&e.flags, EntityFlag_PolyConst)} else {
						t := operand.type
						if is_type_proc(
							type,
						) {t = determine_type_from_polymorphic(ctx, type, operand)}
						if operand.mode == .Addressing_Invalid ||
						   is_type_polymorphic(base_type(t)) {
							is_polymorphic_^ = true
							can_check_fields = false
						}
						if e == nil {
							e = alloc_entity_const_param(
								scope,
								token,
								t,
								operand.value,
								is_type_polymorphic(t),
							)
							e.Constant.param_value = param_value
							e.Constant.field_group_index = field_group_index
						}
					}
				} else {
					if is_type_param {
						e = alloc_entity_type_name(scope, token, type)
						e.TypeName.is_type_alias = true
						sync.atomic_or(&e.flags, EntityFlag_PolyConst)} else {
						e = alloc_entity_const_param(
							scope,
							token,
							type,
							param_value.value,
							is_type_polymorphic(type),
						)
						e.Constant.field_group_index = field_group_index
						e.Constant.param_value = param_value
					}
				}
				sync.atomic_store(&e.state, EntityState_Resolved)
				add_entity(ctx, scope, name, e)
				append(&entities, e)
			}
		}
		if len(entities) > 0 {
			tuple := alloc_type_tuple()
			tuple.Tuple.variables = entities[:]
			polymorphic_params_type = tuple
		}
	}
	_ = can_check_fields
	if !is_polymorphic_^ {
		is_polymorphic_^ = polymorphic_params != nil && poly_operands == nil
	}
	return polymorphic_params_type
}
check_record_poly_operand_specialization :: proc(
	ctx: ^CheckerContext,
	record_type: ^Type,
	poly_operands: ^[dynamic]Operand,
	is_polymorphic_: ^bool,
) -> bool {
	if poly_operands == nil {return false}
	for i := 0; i < len(poly_operands^); i += 1 {
		o := poly_operands^[i]
		if o.mode == .Addressing_Invalid ||
		   is_type_polymorphic(o.type) {return false}
		if record_type == o.type {
			// NOTE(bill): Cycle
			return false
		}
	}
	return true
}
find_polymorphic_record_entity :: proc(
	found_gen_types: ^GenTypesData,
	param_count: int,
	ordered_operands: [dynamic]Operand,
) -> ^Entity {
	for e in found_gen_types.types {
		t := base_type(e.type)
		tuple := get_record_polymorphic_params(t)
		if tuple == nil {
			fmt.assertf(
				false,
				"%s :: %s",
				strings.to_string(type_to_string(e.type)),
				strings.to_string(type_to_string(t)),
			)
		}
		assert(param_count == len(tuple.variables))
		skip := false
		for j := 0; j < param_count; j += 1 {
			p := tuple.variables[j]
			o: Operand
			if j < len(ordered_operands) {o = ordered_operands[j]}
			if o.expr == nil {continue}
			oe := entity_of_node(o.expr)
			if p == oe {
				// NOTE(bill): This is the same type, make sure that it will be be same thing and use that
				// Saves on a lot of checking too below
				continue
			}
			if p.kind == .Entity_TypeName {
				if is_type_polymorphic(o.type) {
					// NOTE(bill): Do not add polymorphic version to the gen_types
					skip = true
					break
				}
				if !are_types_identical(o.type, p.type) {skip = true; break}
			} else if p.kind == .Entity_Constant {
				if !compare_exact_values(
					.Token_CmpEq,
					o.value,
					p.Constant.value,
				) {skip = true; break}
				if !are_types_identical(o.type, p.type) {skip = true; break}
			} else {
				panic("Unknown entity kind")
			}
		}
		if !skip {return e}
	}
	return nil
}
// Set the instantiation's canonical name (e.g. `Foo($T=int)`) before it is published, so a
// concurrent finder never observes a torn Named.name.
// Set the instantiation's canonical name (e.g. `Foo($T=int)`) before it is published, so a
// concurrent finder never observes a torn Named.name.
set_polymorphic_record_instantiation_name :: proc(
	named_type: ^Type,
	original_type: ^Type,
) {
	bt := base_type(named_type)
	if bt.kind != .Type_Struct && bt.kind != .Type_Union {return}
	assert(original_type.kind == .Type_Named)
	e := original_type.Named.type_name
	assert(e.kind == .Entity_TypeName)
	s := gb_string_make_reserve(heap_allocator(), len(e.token.string) + 3)
	s = gb_string_append_fmt(s, "%s(", e.token.string)
	tuple := get_record_polymorphic_params(bt)
	if tuple != nil {
		for i in 0 ..< len(tuple.variables) {
			v := tuple.variables[i]
			name := v.token.string
			if i > 0 {s = gb_string_append_fmt(s, ", ")}
			s = gb_string_append_fmt(s, "$%s", name)
			if v.kind == .Entity_TypeName {
				if v.type != nil && v.type.kind != .Type_Generic {
					s = gb_string_append_fmt(s, "=")
					s = write_type_to_string(s, v.type, false)
				}
			} else if v.kind == .Entity_Constant {
				if v.Constant.value.kind != .ExactValue_Invalid {
					s = gb_string_append_fmt(s, "=")
					s = write_exact_value_to_string(s, v.Constant.value)
				}
			}
		}
	}
	s = gb_string_append_fmt(s, ")")
	new_name := make_string_c(s)
	named_type.Named.name = new_name
	if named_type.Named.type_name != nil {
		named_type.Named.type_name.token.string = new_name
		named_type.Named.type_name.token.flags |= u8(TokenFlag_Synthesized)
	}
}
poly_operands_have_errors :: proc(poly_operands: ^[dynamic]Operand) -> bool {
	if poly_operands == nil {
		return false
	}
	for o in poly_operands^ {
		if o.mode != .Addressing_Type || o.type == nil {
			continue
		}
		bt := base_type(o.type)
		if bt == nil {
			continue
		}
		if bt == t_invalid {
			return true
		}
		if bt.kind == .Type_Struct && sync.atomic_load(&bt.Struct.has_errors) {
			return true
		}
		if bt.kind == .Type_Union && sync.atomic_load(&bt.Union.has_errors) {
			return true
		}
	}
	return false
}
check_struct_type :: proc(
	ctx: ^CheckerContext,
	struct_type: ^Type,
	node: ^Ast,
	poly_operands: ^[dynamic]Operand,
	named_type: ^Type,
	original_type_for_poly: ^Type,
	poly_gen_types_to_unlock: ^GenTypesData,
) {
	assert(is_type_struct(struct_type))
	assert(node.kind == .Ast_StructType)
	st := &node.StructType
	sync.atomic_store(
		&struct_type.Struct.checking_thread,
		i32(current_thread_index()) + 1,
	)
	defer sync.atomic_store(&struct_type.Struct.checking_thread, 0)
	errors_before := error_thread_count()
	context_ := "struct"
	min_field_count := 0
	for field in st.fields {
		#partial switch field.kind {
		case .Ast_ValueDecl:
			f := &field.ValueDecl
			min_field_count += len(f.names)
		case .Ast_Field:
			f := &field.Field
			min_field_count += len(f.names)
		}
	}
	scope_reserve(ctx.scope, min_field_count)
	// Even a one-field `#raw_union` must be marked. RISC-V psABI excludes unions from the hardware
	// floating-point convention. `struct{union{f32}}` goes in `a0` where `struct{f32}` goes in `fa0`.
	if st.is_raw_union {
		struct_type.Struct.is_raw_union = true
		context_ = "struct #raw_union"
	}
	struct_type.Struct.node = node
	struct_type.Struct.scope = ctx.scope
	struct_type.Struct.is_packed = st.is_packed
	struct_type.Struct.is_all_or_none = st.is_all_or_none
	struct_type.Struct.polymorphic_params = check_record_polymorphic_params(
		ctx,
		st.polymorphic_params,
		&struct_type.Struct.is_polymorphic,
		poly_operands,
	)
	wait_signal_set(&struct_type.Struct.polymorphic_wait_signal)
	struct_type.Struct.is_poly_specialized =
		check_record_poly_operand_specialization(
			ctx,
			struct_type,
			poly_operands,
			&struct_type.Struct.is_polymorphic,
		)
	if original_type_for_poly != nil {
		assert(named_type != nil)
		// Finalize the name before publishing so no concurrent reader observes a torn name.
		set_polymorphic_record_instantiation_name(
			named_type,
			original_type_for_poly,
		)
		add_polymorphic_record_entity(
			ctx,
			node,
			named_type,
			original_type_for_poly,
		)
		// Release before field checking to avoid a cross-record ABBA; finders wait on
		// fields_wait_signal (set at the end).
		if poly_gen_types_to_unlock != nil {
			mutex_unlock(&poly_gen_types_to_unlock.mutex)
		}
	}
	if st.min_field_align != nil {
		if st.is_packed {
			error(
				st.min_field_align,
				"'#%s' cannot be applied with '#packed'",
				"min_field_align",
			)
		} else {
			align: i64 = 1
			if check_custom_align(
				ctx,
				st.min_field_align,
				&align,
				"min_field_align",
			) {
				struct_type.Struct.custom_min_field_align = align
			}
		}
	}
	if st.max_field_align != nil {
		if st.is_packed {
			error(
				st.max_field_align,
				"'#%s' cannot be applied with '#packed'",
				"max_field_align",
			)
		} else {
			align: i64 = 1
			if check_custom_align(
				ctx,
				st.max_field_align,
				&align,
				"max_field_align",
			) {
				struct_type.Struct.custom_max_field_align = align
			}
		}
	}
	if st.align != nil {
		if st.is_packed {
			error(st.align, "'#%s' cannot be applied with '#packed'", "align")
		} else {
			align: i64 = 1
			if check_custom_align(ctx, st.align, &align, "align") {
				struct_type.Struct.custom_align = align
			}
		}
	}
	if struct_type.Struct.custom_align != 0 &&
	   struct_type.Struct.custom_align <
		   struct_type.Struct.custom_min_field_align {
		error(
			st.align,
			"#align(%d) is defined to be less than #min_field_align(%d)",
			struct_type.Struct.custom_align,
			struct_type.Struct.custom_min_field_align,
		)
	}
	if struct_type.Struct.custom_max_field_align != 0 &&
	   struct_type.Struct.custom_align >
		   struct_type.Struct.custom_max_field_align {
		error(
			st.align,
			"#align(%d) is defined to be greater than #max_field_align(%d)",
			struct_type.Struct.custom_align,
			struct_type.Struct.custom_max_field_align,
		)
	}
	if struct_type.Struct.custom_max_field_align != 0 &&
	   struct_type.Struct.custom_min_field_align >
		   struct_type.Struct.custom_max_field_align {
		error(
			st.align,
			"#min_field_align(%d) is defined to be greater than #max_field_align(%d)",
			struct_type.Struct.custom_min_field_align,
			struct_type.Struct.custom_max_field_align,
		)
		a := min(
			struct_type.Struct.custom_min_field_align,
			struct_type.Struct.custom_max_field_align,
		)
		b := max(
			struct_type.Struct.custom_min_field_align,
			struct_type.Struct.custom_max_field_align,
		)
		// NOTE(bill): sort them to keep code consistent
		struct_type.Struct.custom_min_field_align = a
		struct_type.Struct.custom_max_field_align = b
	}
	if !struct_type.Struct.is_polymorphic {
		if len(st.where_clauses) > 0 && st.polymorphic_params == nil {
			error(
				st.where_clauses[0],
				"'where' clauses can only be used on structures with polymorphic parameters",
			)
		} else {
			where_clause_ok := evaluate_where_clauses(
				ctx,
				node,
				ctx.scope,
				&st.where_clauses,
				!poly_operands_have_errors(poly_operands),
			)
			_ = where_clause_ok
		}
		sync.atomic_store(
			&struct_type.Struct.has_errors,
			error_thread_count() != errors_before,
		)
		check_struct_fields(
			ctx,
			node,
			&struct_type.Struct.fields,
			cast(^^string)&struct_type.Struct.tags,
			st.fields[:],
			min_field_count,
			struct_type,
			context_,
		)
		if st.is_simple {
			success := true
			for f in struct_type.Struct.fields {
				if !is_type_nearly_simple_compare(f.type) {
					s := type_to_string(f.type)
					error(
						f.token,
						"'struct #simple' requires all fields to be at least 'nearly simple compare', got %s",
						strings.to_string(s),
					)
					gb_string_free(s)
				}
			}
			if success {
				struct_type.Struct.is_simple = true
			}
		}
	}
	sync.atomic_store(
		&struct_type.Struct.has_errors,
		error_thread_count() != errors_before,
	)
	wait_signal_set(&struct_type.Struct.fields_wait_signal)
}
check_union_type :: proc(
	ctx: ^CheckerContext,
	union_type: ^Type,
	node: ^Ast,
	poly_operands: ^[dynamic]Operand,
	named_type: ^Type,
	original_type_for_poly: ^Type,
	poly_gen_types_to_unlock: ^GenTypesData,
) {
	assert(is_type_union(union_type))
	assert(node.kind == .Ast_UnionType)
	ut := &node.UnionType
	sync.atomic_store(
		&union_type.Union.checking_thread,
		i32(current_thread_index()) + 1,
	)
	defer sync.atomic_store(&union_type.Union.checking_thread, 0)
	errors_before := error_thread_count()
	union_type.Union.node = node
	union_type.Union.scope = ctx.scope
	union_type.Union.polymorphic_params = check_record_polymorphic_params(
		ctx,
		ut.polymorphic_params,
		&union_type.Union.is_polymorphic,
		poly_operands,
	)
	wait_signal_set(&union_type.Union.polymorphic_wait_signal)
	union_type.Union.is_poly_specialized =
		check_record_poly_operand_specialization(
			ctx,
			union_type,
			poly_operands,
			&union_type.Union.is_polymorphic,
		)
	if original_type_for_poly != nil {
		assert(named_type != nil)
		// Finalize the name before publishing (see set_polymorphic_record_instantiation_name).
		set_polymorphic_record_instantiation_name(
			named_type,
			original_type_for_poly,
		)
		add_polymorphic_record_entity(
			ctx,
			node,
			named_type,
			original_type_for_poly,
		)
		// Release before variant checking to avoid a cross-record ABBA; finders wait on
		// variants_wait_signal (set at the end). Mirrors check_struct_type.
		if poly_gen_types_to_unlock != nil {
			mutex_unlock(&poly_gen_types_to_unlock.mutex)
		}
	}
	if !union_type.Union.is_polymorphic {
		if len(ut.where_clauses) > 0 && ut.polymorphic_params == nil {
			error(
				ut.where_clauses[0],
				"'where' clauses can only be used on unions with polymorphic parameters",
			)
		} else {
			where_clause_ok := evaluate_where_clauses(
				ctx,
				node,
				ctx.scope,
				&ut.where_clauses,
				!poly_operands_have_errors(poly_operands),
			)
			_ = where_clause_ok
		}
		sync.atomic_store(
			&union_type.Union.has_errors,
			error_thread_count() != errors_before,
		)
	}
	variants := make([dynamic]^Type, 0, len(ut.variants), permanent_allocator())
	for node in ut.variants {
		if union_type.Union.is_polymorphic {
			// Skip checking variant types of a template that is unspecialized or instantiated with
			// polymorphic operands (e.g. `Maybe(Box($T))`): a variant may reference a mutually-recursive
			// polymorphic union and recurse unboundedly. Mirrors check_struct_type.
			continue
		}
		variant_errors_before := error_thread_count()
		t := check_type_expr(ctx, node, nil)
		t = check_record_member_type_polymorphism(
			ctx,
			node,
			t,
			variant_errors_before,
		)
		if t != nil && t != t_invalid {
			ok := true
			t = default_type(t)
			if is_type_untyped(t) {
				ok = false
				str := type_to_string(t)
				error(
					node,
					"Invalid variant type in union '%s'",
					strings.to_string(str),
				)
				gb_string_free(str)
			} else if is_type_empty_union(t) {
				base := base_type(t)
				if base == nil || base.kind != .Type_Union || base.Union.node == nil {
					ok = false
					str := type_to_string(t)
					error(
						node,
						"Invalid variant type in union '%s'",
						strings.to_string(str),
					)
					gb_string_free(str)
				}
			} else {
				for other, j in variants {
					// Distinct polymorphic type variables (e.g. `$A`, `$B`) are distinct variants even
					// though are_types_identical treats all unbound generics as equal.
					if other.kind == .Type_Generic &&
					   t.kind == .Type_Generic &&
					   other.Generic.specialized == nil &&
					   t.Generic.specialized == nil &&
					   other.Generic.interned_name != t.Generic.interned_name {
						continue
					}
					if union_variant_index_types_equal(t, other) {
						ok = false
						begin_error_block()
						defer end_error_block()
						str := type_to_string(t)
						error(node, "Duplicate variant type '%s'", strings.to_string(str))
						if j < len(ut.variants) {
							error_line(
								"\tPrevious found at %s\n",
								token_pos_to_string(ast_token(ut.variants[j]).pos),
							)
						}
						gb_string_free(str)
						break
					}
				}
			}
			if ok {
				append(&variants, t)
				if ut.kind == .UnionType_shared_nil {
					if !type_has_nil(t) {
						s := type_to_string(t)
						error(
							node,
							"Each variant of a union with #shared_nil must have a 'nil' value, got %s",
							strings.to_string(s),
						)
						gb_string_free(s)
					}
				}
			}
		}
	}
	union_type.Union.variants = variants[:]
	union_type.Union.kind = ut.kind
	#partial switch ut.kind {
	case .UnionType_no_nil:
		if union_type.Union.is_polymorphic {
			assert(len(variants) == 0)
			if len(ut.variants) != 1 {
				break
			}
		}
		if len(variants) < 2 {
			error(node, "A union with #no_nil must have at least 2 variants")
		}
	}
	if ut.align != nil {
		custom_align: i64 = 1
		if check_custom_align(ctx, ut.align, &custom_align, "align") {
			if len(variants) == 0 {
				error(ut.align, "An empty union cannot have a custom alignment")
			} else {
				union_type.Union.custom_align = custom_align
			}
		}
	}
	// An anonymous union with a polymorphic variant (e.g. `union{$T, int}`) is itself polymorphic.
	// is_type_polymorphic(Union) only reads this flag (its variant loop is disabled to avoid a
	// recursion bug), so compute it once here from the resolved variants.
	if !union_type.Union.is_polymorphic {
		for v in union_type.Union.variants {
			if is_type_polymorphic(v) {
				union_type.Union.is_polymorphic = true
				break
			}
		}
	}
	sync.atomic_store(
		&union_type.Union.has_errors,
		error_thread_count() != errors_before,
	)
	wait_signal_set(&union_type.Union.variants_wait_signal)
}
check_enum_type :: proc(
	ctx: ^CheckerContext,
	enum_type: ^Type,
	named_type: ^Type,
	node: ^Ast,
) {
	et := &node.EnumType
	fmt.assertf(
		node.kind == Ast_EnumType,
		"expected '%s' got '%s'",
		ast_strings[Ast_EnumType],
		ast_strings[node.kind],
	)
	assert(is_type_enum(enum_type))

	enum_type.Enum.base_type = t_int
	enum_type.Enum.scope = ctx.scope

	base_type := t_int
	base_type_implicit := unparen_expr(et.base_type) == nil
	if !base_type_implicit {
		base_type = check_type(ctx, et.base_type)
	}

	if base_type == nil ||
	   base_type == t_invalid ||
	   !is_type_integer(base_type) {
		error(node, "Base type for enumeration must be an integer")
		return
	}
	if is_type_enum(base_type) {
		error(node, "Base type for enumeration cannot be another enumeration")
		return
	}
	if is_type_integer_128bit(base_type) {
		error(node, "Base type for enumeration cannot be a 128-bit integer")
		return
	}

	// NOTE(bill): Must be up here for the 'check_init_constant' system
	enum_type.Enum.base_type = base_type

	fields := make([dynamic]^Entity, 0, len(et.fields), permanent_allocator())

	constant_type := enum_type
	if named_type != nil {
		constant_type = named_type
	}

	iota := exact_value_i64(-1)
	min_value := exact_value_i64(0)
	max_value := exact_value_i64(0)
	min_value_index := 0
	max_value_index := 0
	min_value_set := false
	max_value_set := false

	scope_reserve(ctx.scope, len(et.fields))

	// Allocate all at once
	entities_to_use := permanent_alloc_array(Entity, len(et.fields))
	entities_to_use_index := 0

	for i in 0 ..< len(et.fields) {
		field := et.fields[i]
		ident: ^Ast
		init: ^Ast
		entity_flags: u32
		if field.kind != Ast_EnumFieldValue {
			error(field, "An enum field's name must be an identifier")
			continue
		}
		ident = field.EnumFieldValue.name
		init = field.EnumFieldValue.value
		if ident == nil || ident.kind != Ast_Ident {
			error(field, "An enum field's name must be an identifier")
			continue
		}
		docs := field.EnumFieldValue.docs
		comment := field.EnumFieldValue.comment

		name := ident.Ident.token.string

		if init != nil {
			o: Operand
			check_expr(ctx, &o, init)
			if o.mode != Addressing_Constant {
				error(init, "Enumeration value must be a constant")
				o.mode = Addressing_Invalid
			}
			if o.mode != Addressing_Invalid {
				check_assignment(ctx, &o, constant_type, "enumeration")
			}
			if o.mode != Addressing_Invalid {
				iota = o.value
			} else {
				iota = exact_binary_operator_value(Token_Add, iota, exact_value_i64(1))
			}
		} else {
			iota = exact_binary_operator_value(Token_Add, iota, exact_value_i64(1))
			entity_flags |= EntityConstantFlag_ImplicitEnumValue

			if !base_type_implicit {
				bits_iota := mp_count_bits(&iota.value_integer)
				bits_type := i32(type_size_of(base_type)) * 8
				if bits_iota > int(bits_type) {
					begin_error_block()
					defer end_error_block()

					a := expr_to_string(ident)
					b := exact_value_to_string(iota)
					c := type_to_string(base_type)
					d := type_to_string(constant_type)
					defer {
						gb_string_free(a)
						gb_string_free(b)
						gb_string_free(c)
						gb_string_free(d)
					}

					error(
						ident,
						"'%s' gets value '%s' which overflows base type '%s' of enumeration '%s'",
						strings.to_string(a),
						strings.to_string(b),
						strings.to_string(c),
						strings.to_string(d),
					)
				}
			}
		}

		// NOTE(bill): Skip blank identifiers
		if is_blank_ident(name) {
			continue
		}

		if min_value_set {
			if compare_exact_values(Token_Gt, min_value, iota) {
				min_value_index = i
				min_value = iota
			}
		} else {
			min_value_index = i
			min_value = iota
			min_value_set = true
		}
		if max_value_set {
			if compare_exact_values(Token_Lt, max_value, iota) {
				max_value_index = i
				max_value = iota
			}
		} else {
			max_value_index = i
			max_value = iota
			max_value_set = true
		}

		// Entity *e = alloc_entity_constant(ctx->scope, ident->Ident.token, constant_type, iota);
		e := &entities_to_use[entities_to_use_index]
		entities_to_use_index += 1
		token := ident.Ident.token
		e.kind = Entity_Constant
		sync.atomic_store(&e.state, EntityState_Unresolved)
		e.scope = ctx.scope
		e.token = token
		e.type = constant_type
		e.id = next_entity_id()
		if token.pos.file_id != 0 {
			e.file = thread_unsafe_get_ast_file_from_id(token.pos.file_id)
		}

		sync.atomic_store(&e.interned_name.value, ident.Ident.interned.value)
		sync.atomic_store(&e.interned_name_hash, ident.Ident.hash)

		e.Constant.value = iota
		sync.atomic_store(&e.identifier, ident)
		sync.atomic_or(&e.flags, EntityFlag_Visited)
		sync.atomic_store(&e.state, EntityState_Resolved)
		e.Constant.flags |= entity_flags
		e.Constant.docs = docs
		e.Constant.comment = comment
		e.Constant.init_expr = init

		interned := entity_interned_name(e)

		if scope_lookup_current(ctx.scope, interned) != nil {
			error(ident, "'%s' is already declared in this enumeration", name)
		} else {
			add_entity(ctx, ctx.scope, nil, e)
			add_semantic_ident(ctx.info, ident, e, true)
			append(&fields, e)
			// TODO(bill): Should I add a use for the enum value?
			add_entity_use(ctx, field, e)
		}
	}
	assert(len(fields) <= len(et.fields))

	enum_type.Enum.fields = fields
	enum_type.Enum.min_value^ = min_value
	enum_type.Enum.max_value^ = max_value

	enum_type.Enum.min_value_index = min_value_index
	enum_type.Enum.max_value_index = max_value_index
}
check_bit_field_type :: proc(
	ctx: ^CheckerContext,
	bit_field_type: ^Type,
	named_type: ^Type,
	node: ^Ast,
) {
	assert(node.kind == Ast_BitFieldType)
	bf := &node.BitFieldType
	assert(is_type_bit_field(bit_field_type))
	backing_type := check_type(ctx, bf.backing_type)
	bit_field_type.BitField.backing_type =
		backing_type != nil ? backing_type : t_u8
	bit_field_type.BitField.scope = ctx.scope
	if backing_type == nil {
		error(
			bf.backing_type,
			"Backing type for a bit_field must be an integer or an array of an integer",
		)
		return
	}
	// A polymorphic backing (e.g. `bit_field $T {...}`) has an unknown size/endianness until it is
	// instantiated, so the backing-dependent validations below are skipped for it.
	backing_is_polymorphic := is_type_polymorphic(backing_type)
	if !backing_is_polymorphic &&
	   !is_valid_bit_field_backing_type(backing_type) {
		error(
			bf.backing_type,
			"Backing type for a bit_field must be an integer or an array of an integer",
		)
		return
	}
	fields := make([dynamic]^Entity, 0, len(bf.fields), permanent_allocator())
	bit_sizes := make([dynamic]u8, 0, len(bf.fields), permanent_allocator())
	tags := make([dynamic]string, 0, len(bf.fields), permanent_allocator())
	maximum_bit_size :=
		backing_is_polymorphic ? max(u64) : u64(8 * type_size_of(backing_type))
	total_bit_size: u64
	for i := 0; i < len(bf.fields); i += 1 {
		field_src_index := i32(i)
		field := bf.fields[i]
		if field.kind !=
		   Ast_BitFieldField {error(field, "Invalid AST for a bit_field"); continue}
		f := &field.BitFieldField
		if f.name == nil ||
		   f.name.kind !=
			   Ast_Ident {error(field, "A bit_field's field name must be an identifier"); continue}
		docs := f.docs
		comment := f.comment
		name := f.name.Ident.token.string
		interned := f.name.Ident.interned
		if f.type ==
		   nil {error(field, "A bit_field's field must have a type"); continue}
		type := check_type(ctx, f.type)
		if type_size_of(type) >
		   8 {error(f.type, "The type of a bit_field's field must be <= 8 bytes, got %d", type_size_of(type))}
		if is_type_untyped(type) {
			s := type_to_string(type)
			error(
				f.type,
				"The type of a bit_field's field must be a typed integer, enum, or boolean, got %s",
				strings.to_string(s),
			)
			gb_string_free(s)
		} else if !(is_type_integer(type) ||
			   is_type_enum(type) ||
			   is_type_boolean(type)) {
			s := type_to_string(type)
			error(
				f.type,
				"The type of a bit_field's field must be an integer, enum, or boolean, got %s",
				strings.to_string(s),
			)
			gb_string_free(s)
		}
		if f.bit_size ==
		   nil {error(field, "A bit_field's field must have a specified bit size"); continue}
		o: Operand
		check_expr(ctx, &o, f.bit_size)
		if o.mode !=
		   Addressing_Constant {error(f.bit_size, "A bit_field's specified bit size must be a constant"); o.mode = Addressing_Invalid}
		if o.value.kind == ExactValue_Float ||
		   o.value.kind ==
			   ExactValue_Rational {o.value = exact_value_to_integer(o.value)}
		if f.bit_size.kind == Ast_BinaryExpr &&
		   f.bit_size.BinaryExpr.op.kind == Token_Or {
			s := expr_to_string(f.bit_size)
			error(
				f.bit_size,
				"Wrap the expression in parentheses, e.g. (%s)",
				strings.to_string(s),
			)
			gb_string_free(s)
		}
		if o.mode == Addressing_Constant {
			convert_to_typed(ctx, &o, t_int)
			if o.mode == Addressing_Invalid {o.value = exact_value_i64(1)}
		}
		bit_size := o.value
		if bit_size.kind != ExactValue_Integer {
			s := expr_to_string(f.bit_size)
			error(
				f.bit_size,
				"Expected an integer constant value for the specified bit size, got %s",
				strings.to_string(s),
			)
			gb_string_free(s)
		}
		if scope_lookup_current(ctx.scope, interned) != nil {
			error(f.name, "'%s' is already declared in this bit_field", name)
		} else {
			bit_size_i64 := exact_value_to_i64(bit_size)
			bit_size_u8: u8
			if bit_size_i64 <=
			   0 {error(f.bit_size, "A bit_field's specified bit size cannot be <= 0, got %d", bit_size_i64); bit_size_i64 = 1}
			if bit_size_i64 >
			   64 {error(f.bit_size, "A bit_field's specified bit size cannot exceed 64 bits, got %d", bit_size_i64); bit_size_i64 = 64}
			sz := 8 * type_size_of(type)
			if bit_size_i64 >
			   sz {error(f.bit_size, "A bit_field's specified bit size cannot exceed its type, got %d, expect <=%d", bit_size_i64, sz); bit_size_i64 = sz}
			bit_size_u8 = u8(bit_size_i64)
			e := alloc_entity_field(
				ctx.scope,
				f.name.Ident.token,
				type,
				false,
				field_src_index,
			)
			e.Variable.docs = docs
			e.Variable.comment = comment
			e.Variable.bit_field_bit_size = bit_size_u8
			sync.atomic_or(&e.flags, EntityFlag_BitFieldField)
			add_entity(ctx, ctx.scope, nil, e)
			add_semantic_ident(ctx.info, f.name, e, true)
			append(&fields, e)
			append(&bit_sizes, bit_size_u8)
			tag := f.tag.string
			if len(tag) != 0 &&
			   unquote_string(permanent_allocator(), &tag, 0, tag[0] == '`') == 0 {
				error(f.tag, "Invalid string literal")
				tag = ""
			}
			append(&tags, tag)
			add_entity_use(ctx, field, e)
			total_bit_size += u64(bit_size_u8)
		}
	}
	assert(len(fields) <= len(bf.fields))
	bit_offsets := make([]i64, len(fields), permanent_allocator())
	curr_offset: i64
	for i := 0;
	    i < len(bit_sizes);
	    i += 1 {bit_offsets[i] = curr_offset; curr_offset += i64(bit_sizes[i])}
	if total_bit_size > maximum_bit_size {
		s := type_to_string(backing_type)
		error(
			node,
			"The total bit size of a bit_field's fields (%d) must fit into its backing type's (%s) bit size of %d",
			total_bit_size,
			strings.to_string(s),
			maximum_bit_size,
		)
		gb_string_free(s)
	}
	EndianKind :: enum {
		Endian_Unknown,
		Endian_Native,
		Endian_Little,
		Endian_Big,
	}
	determine_endian_kind :: proc(type: ^Type) -> EndianKind {
		if is_type_boolean(type) {
			// NOTE(bill): it doesn't matter, and when it does,
			// that api is absolutely stupid
			return .Endian_Unknown
		} else if type_size_of(type) < 2 {return .Endian_Unknown
		} else if is_type_endian_specific(type) {
			if is_type_endian_little(
				type,
			) {return .Endian_Little} else {return .Endian_Big}
		}
		return .Endian_Native
	}
	backing_type_elem :=
		backing_is_polymorphic ? backing_type : core_array_type(backing_type)
	backing_type_elem_size :=
		backing_is_polymorphic ? 0 : type_size_of(backing_type_elem)
	backing_type_endian_kind :=
		backing_is_polymorphic ? EndianKind.Endian_Unknown : determine_endian_kind(backing_type_elem)
	endian_kind := EndianKind.Endian_Unknown
	for f in fields {
		field_kind := determine_endian_kind(f.type)
		field_size := type_size_of(f.type)
		if field_kind != .Endian_Unknown &&
		   backing_type_endian_kind != field_kind &&
		   field_size > 1 &&
		   backing_type_elem_size > 1 {
			error(
				f.token,
				"All 'bit_field' field types must match the same endian kind as the backing type, i.e. all native, all little, or all big",
			)
		}
		if endian_kind == .Endian_Unknown {endian_kind = field_kind
		} else if field_kind != .Endian_Unknown &&
		   endian_kind != field_kind &&
		   field_size > 1 {
			error(
				f.token,
				"All 'bit_field' field types must be of the same endian variety, i.e. all native, all little, or all big",
			)
		}
	}
	/*
	#if 0 // Reconsider at a later date
	if (bit_sizes.count > 0 && is_type_integer(backing_type)) {
		bool all_booleans = is_type_boolean(fields[0]->type);
		bool all_ones = bit_sizes[0] == 1;
		if (all_ones && all_booleans) {
			for_array(i, bit_sizes) {
				all_ones = bit_sizes[i] == 1;
				if (!all_ones) {
					break;
				}
				all_booleans = is_type_boolean(fields[i]->type);
				if (!all_booleans) {
					break;
				}
			}
			if (all_ones && all_booleans) {
				if (ast_file_vet_style(ctx->file)) {
					char const *msg = "This 'bit_field' is better expressed as a 'bit_set' since all of the fields are booleans, of 1-bit in size, and the backing type is an integer (-vet-style)";
					error(node, msg);
				} else {
					char const *msg = "This 'bit_field' might be better expressed as a 'bit_set' since all of the fields are booleans, of 1-bit in size, and the backing type is an integer";
					warning(node, msg);
				}
			}
		}
	}
	#endif

*/
	bit_field_type.BitField.fields = fields[:]
	bit_field_type.BitField.bit_sizes = bit_sizes[:]
	bit_field_type.BitField.bit_offsets = bit_offsets
	bit_field_type.BitField.tags = raw_data(tags[:])
}
is_type_valid_bit_set_range :: proc(t: ^Type) -> bool {
	if is_type_integer(t) {return true}
	if is_type_rune(t) {return true}
	return false
}
narrowest_integer_type_for_bits :: proc(
	like: ^Type,
	needed_bits: i64,
) -> ^Type {
	if needed_bits > 128 {return nil}
	is_unsigned := is_type_unsigned(like)
	little := false
	big := false
	bt := core_type(like)
	if bt != nil && bt.kind == Type_Basic {
		little = (bt.Basic.flags & BasicFlag_EndianLittle) != 0
		big = (bt.Basic.flags & BasicFlag_EndianBig) != 0
	}
	native_u := [5]^Type{t_u8, t_u16, t_u32, t_u64, t_u128}
	native_i := [5]^Type{t_i8, t_i16, t_i32, t_i64, t_i128}
	little_u := [4]^Type{t_u16le, t_u32le, t_u64le, t_u128le}
	little_i := [4]^Type{t_i16le, t_i32le, t_i64le, t_i128le}
	big_u := [4]^Type{t_u16be, t_u32be, t_u64be, t_u128be}
	big_i := [4]^Type{t_i16be, t_i32be, t_i64be, t_i128be}
	candidates := native_u[:]
	if little {
		candidates = is_unsigned ? little_u[:] : little_i[:]
	} else if big {
		candidates = is_unsigned ? big_u[:] : big_i[:]
	} else {
		candidates = is_unsigned ? native_u[:] : native_i[:]
	}
	for i := 0; i < len(candidates); i += 1 {
		if 8 * type_size_of(candidates[i]) >= needed_bits {return candidates[i]}
	}
	return nil
}
suggest_bit_set_backing_type :: proc(
	elem: ^Ast,
	underlying: ^Type,
	upper: i64,
	note_lower_bound_forced: bool,
) {
	needed_bits := upper + 1
	unit := t_u64
	if underlying != nil {
		bt := base_type(underlying)
		unit = bt.kind == Type_Array ? bt.Array.elem : underlying
	}
	unit_bits := 8 * type_size_of(unit)
	count := unit_bits > 0 ? (needed_bits + unit_bits - 1) / unit_bits : 1
	scalar := narrowest_integer_type_for_bits(unit, needed_bits)
	show_scalar := scalar != nil
	show_array := count >= 2
	es := expr_to_string(elem)
	us := type_to_string(unit)
	lead :=
		underlying != nil ? "\tSuggestion: A larger backing type is required, e.g. " : "\tSuggestion: An explicit backing integer or array type may be specified to allow for a larger range, e.g. "
	if show_scalar && show_array {
		ss := type_to_string(scalar)
		error_line(
			"%s'bit_set[%s; %s]' or 'bit_set[%s; [%d]%s]'\n",
			lead,
			strings.to_string(es),
			strings.to_string(ss),
			strings.to_string(es),
			count,
			strings.to_string(us),
		)
		gb_string_free(ss)
	} else if show_scalar {
		ss := type_to_string(scalar)
		error_line(
			"%s'bit_set[%s; %s]'\n",
			lead,
			strings.to_string(es),
			strings.to_string(ss),
		)
		gb_string_free(ss)
	} else {
		error_line(
			"%s'bit_set[%s; [%d]%s]'\n",
			lead,
			strings.to_string(es),
			count,
			strings.to_string(us),
		)
	}
	if note_lower_bound_forced {
		error_line(
			"\t            Note: an explicit backing type forces the lower bound of the bit_set to be 0\n",
		)
	}
	gb_string_free(us)
	gb_string_free(es)
}
check_bit_set_type :: proc(
	c: ^CheckerContext,
	type: ^Type,
	named_type: ^Type,
	node: ^Ast,
) {
	assert(node.kind == Ast_BitSetType)
	bs := &node.BitSetType
	assert(type.kind == Type_BitSet)
	type.BitSet.node = node
	type.BitSet.elem = t_invalid
	/* i64 const DEFAULT_BITS = cast(i64)(8*build_context.word_size); */
	MAX_BITS :: i64(128)
	base := unparen_expr(bs.elem)
	if is_ast_range(base) {
		assert(base.kind == Ast_BinaryExpr)
		be := &base.BinaryExpr
		lhs, rhs: Operand
		check_expr(c, &lhs, be.left)
		check_expr(c, &rhs, be.right)
		if lhs.mode == Addressing_Invalid ||
		   rhs.mode == Addressing_Invalid {return}
		convert_to_typed(c, &lhs, rhs.type)
		if lhs.mode == Addressing_Invalid {return}
		convert_to_typed(c, &rhs, lhs.type)
		if rhs.mode == Addressing_Invalid {return}
		if !are_types_identical(lhs.type, rhs.type) {
			if lhs.type != t_invalid && rhs.type != t_invalid {
				xt := type_to_string(lhs.type)
				yt := type_to_string(rhs.type)
				expr_str := expr_to_string(bs.elem)
				error(
					bs.elem,
					"Mismatched types in range '%s' : '%s' vs '%s'",
					strings.to_string(expr_str),
					strings.to_string(xt),
					strings.to_string(yt),
				)
				gb_string_free(expr_str); gb_string_free(yt); gb_string_free(xt)
			}
			return
		}
		if !is_type_valid_bit_set_range(lhs.type) {
			str := type_to_string(lhs.type)
			error(
				bs.elem,
				"'%s' is invalid for an interval expression, expected an integer or rune",
				strings.to_string(str),
			)
			gb_string_free(str)
			return
		}
		if lhs.mode != Addressing_Constant || rhs.mode != Addressing_Constant {
			error(bs.elem, "Intervals must be constant values")
			return
		}
		iv := exact_value_to_integer(lhs.value)
		jv := exact_value_to_integer(rhs.value)
		assert(iv.kind == ExactValue_Integer)
		assert(jv.kind == ExactValue_Integer)
		i := iv.value_integer
		j := jv.value_integer
		if big_int_cmp(&i, &j) > 0 {
			a := heap_allocator()
			si := big_int_to_string(a, &i)
			sj := big_int_to_string(a, &j)
			error(
				bs.elem,
				"Lower interval bound larger than upper bound, %s .. %s",
				si,
				sj,
			)
			delete(si, a); delete(sj, a)
			return
		}
		t := default_type(lhs.type)
		if bs.underlying != nil {
			u := check_type(c, bs.underlying)
			if !is_valid_bit_field_backing_type(u) {
				ts := type_to_string(u)
				error(
					bs.underlying,
					"Expected an underlying integer or array of integers for the bit set, got %s",
					strings.to_string(ts),
				)
				gb_string_free(ts)
				return
			}
			type.BitSet.underlying = u
		}
		if !check_representable_as_constant(c, iv, t, nil) {
			a := heap_allocator(
				
			); s := big_int_to_string(a, &i); ts := type_to_string(t)
			error(bs.elem, "%s is not representable by %s", s, strings.to_string(ts))
			gb_string_free(ts); delete(s, a); return
		}
		if !check_representable_as_constant(c, jv, t, nil) {
			a := heap_allocator(
				
			); s := big_int_to_string(a, &j); ts := type_to_string(t)
			error(bs.elem, "%s is not representable by %s", s, strings.to_string(ts))
			gb_string_free(ts); delete(s, a); return
		}
		lower := big_int_to_i64(&i)
		upper := big_int_to_i64(&j)
		actual_lower := lower
		bits := MAX_BITS
		if type.BitSet.underlying != nil {
			bits = 8 * type_size_of(type.BitSet.underlying)
			if lower > 0 {actual_lower = 0} else if lower < 0 {
				error(
					bs.elem,
					"bit_set does not allow a negative lower bound (%d) when an underlying type is set",
					lower,
				)
			}
		}
		bits_required := upper - actual_lower
		#partial switch be.op.kind {
		case Token_Ellipsis, Token_RangeFull:
			bits_required += 1
		}
		is_valid := true
		#partial switch be.op.kind {
		case Token_Ellipsis, Token_RangeFull:
			if upper - lower >= bits {is_valid = false}
		case Token_RangeHalf:
			if upper - lower > bits {is_valid = false}
			upper -= 1
		}
		if !is_valid {
			begin_error_block(); defer end_error_block()
			if actual_lower != lower {
				error(
					bs.elem,
					"bit_set range is greater than %d bits, %d bits are required (internally the lower bound was changed to 0 as an underlying type was set)",
					bits,
					bits_required,
				)
				suggest_bit_set_backing_type(
					bs.elem,
					type.BitSet.underlying,
					upper,
					false,
				)
			} else {
				error(
					bs.elem,
					"bit_set range is greater than %d bits, %d bits are required",
					bits,
					bits_required,
				)
				if lower >= 0 {suggest_bit_set_backing_type(
						bs.elem,
						type.BitSet.underlying,
						upper,
						/*note_lower_bound_forced*/
						lower > 0,
					)}
			}
		}
		type.BitSet.elem = t
		type.BitSet.lower = lower
		type.BitSet.upper = upper
	} else {
		elem := check_type_expr(c, bs.elem, nil)
		type.BitSet.elem = elem
		if !is_type_valid_bit_set_elem(elem) {
			error(bs.elem, "Expected an enum type for a bit_set")
		} else {
			et := base_type(elem)
			if et.kind == Type_Enum {
				if !is_type_integer(et.Enum.base_type) {
					error(bs.elem, "Enum type for bit_set must be an integer")
					return
				}
				lower := max(i64)
				upper := min(i64)
				for e in et.Enum.fields {
					if e.kind != Entity_Constant {continue}
					value := exact_value_to_integer(e.Constant.value)
					assert(value.kind == ExactValue_Integer)
					// NOTE(bill): enum types should be able to store i64 values
					x := big_int_to_i64(&value.value_integer)
					lower = min(lower, x)
					upper = max(upper, x)
				}
				if len(et.Enum.fields) == 0 {lower = 0; upper = 0}
				assert(lower <= upper)
				lower_changed := false
				bits := MAX_BITS
				if bs.underlying != nil {
					u := check_type(c, bs.underlying)
					if !is_valid_bit_field_backing_type(u) {
						ts := type_to_string(u)
						error(
							bs.underlying,
							"Expected an underlying integer or array of integers for the bit set, got %s",
							strings.to_string(ts),
						)
						gb_string_free(ts)
						return
					}
					type.BitSet.underlying = u
					bits = 8 * type_size_of(u)
					if lower > 0 {lower = 0; lower_changed = true} else if lower < 0 {
						s := type_to_string(elem)
						error(
							bs.elem,
							"bit_set does not allow a negative lower bound (%d) of the element type '%s' when an underlying type is set",
							lower,
							strings.to_string(s),
						)
						gb_string_free(s)
					}
				}
				if upper - lower >= bits {
					begin_error_block(); defer end_error_block()
					bits_required := upper - lower + 1
					if lower_changed {
						error(
							bs.elem,
							"bit_set range is greater than %d bits, %d bits are required (internally the lower bound was changed to 0 as an underlying type was set)",
							bits,
							bits_required,
						)
						suggest_bit_set_backing_type(
							bs.elem,
							type.BitSet.underlying,
							upper,
							false,
						)
					} else {
						error(
							bs.elem,
							"bit_set range is greater than %d bits, %d bits are required",
							bits,
							bits_required,
						)
						if lower >= 0 {suggest_bit_set_backing_type(
								bs.elem,
								type.BitSet.underlying,
								upper,
								/*note_lower_bound_forced*/
								lower > 0,
							)}
					}
				}
				type.BitSet.lower = lower
				type.BitSet.upper = upper
			}
		}
	}
}
// If `specialization` is a polymorphic-record specialization that has been published into
// its originating record's `gen_types` cache, return that cache's `GenTypesData`. Its
// `RecursiveMutex` guards concurrent `find_polymorphic_record_entity` reads, so the
// in-place finalization below must hold it. Returns nullptr otherwise.
gen_types_data_of_specialization :: proc(
	specialization: ^Type,
) -> ^GenTypesData {
	if specialization != nil &&
	   specialization.kind == Type_Named &&
	   specialization.Named.type_name != nil {
		orig := specialization.Named.type_name.TypeName.original_type_for_parapoly
		if orig != nil && orig.kind == Type_Named {
			return orig.Named.gen_types_data
		}
	}
	return nil
}
poly_generic_entity :: proc(g: ^Type) -> ^Entity {
	assert(g.kind == Type_Generic)
	if g.Generic.scope == nil {return nil}
	return scope_lookup(g.Generic.scope, g.Generic.interned_name, 0)
}
poly_subst_find :: proc(s: ^PolySubst, key: ^Entity) -> ^PolyBinding {
	for &b in s.items {
		if b.key == key {return &b}
	}
	return nil
}
poly_subst_add :: proc(s: ^PolySubst, key: ^Entity, b: PolyBinding) -> bool {
	b := b
	if key == nil {return false}
	prev := poly_subst_find(s, key)
	if prev != nil {
		if prev.kind != b.kind {return false}
		#partial switch b.kind {
		case PolyBind_Type:
			return are_types_identical(prev.type, b.type)
		case PolyBind_Value:
			return compare_exact_values(Token_CmpEq, prev.value, b.value)
		case PolyBind_EnumArray:
			return are_types_identical(prev.type, b.type)
		}
		return false
	}
	b.key = key
	append(&s.items, b)
	return true
}
poly_subst_bind_type :: proc(s: ^PolySubst, key: ^Entity, t: ^Type) -> bool {
	return poly_subst_add(s, key, PolyBinding{nil, PolyBind_Type, t, {}, nil})
}
poly_subst_bind_value :: proc(
	s: ^PolySubst,
	key: ^Entity,
	v: ExactValue,
	value_type: ^Type,
) -> bool {
	return poly_subst_add(
		s,
		key,
		PolyBinding{nil, PolyBind_Value, nil, v, value_type},
	)
}
poly_subst_bind_enum_array :: proc(
	s: ^PolySubst,
	key: ^Entity,
	ea: ^Type,
) -> bool {
	return poly_subst_add(
		s,
		key,
		PolyBinding{nil, PolyBind_EnumArray, ea, {}, nil},
	)
}
// Integer payload of a PolyBind_Value used as a count (array/matrix/simd dimension).
poly_binding_count :: proc(b: ^PolyBinding) -> i64 {
	assert(b.kind == PolyBind_Value && b.value.kind == ExactValue_Integer)
	return big_int_to_i64(&b.value.value_integer)
}
// True when `source` is an instantiation of the bare polymorphic record template `spec` (the form a
// `$T/Stack` constraint takes), via its `polymorphic_parent` link.
subst_source_is_template_instance :: proc(source: ^Type, spec: ^Type) -> bool {
	sb := base_type(source)
	if sb.kind == Type_Struct {return sb.Struct.polymorphic_parent == spec}
	if sb.kind == Type_Union {return sb.Union.polymorphic_parent == spec}
	return false
}
// Match a constraint `spec` against `source` (does `$T/spec` accept `source`?), binding spec's nested
// vars. Covers: a bare template, record conformance (via the Named types), an untyped source's default
// type, or a base-typed structural match for everything else — so unlike a plain subst_unify it sees
// through named/distinct types (e.g. `[dynamic]$E` vs a `distinct [dynamic]V`). Anything it cannot
// cleanly resolve (subtyping, untyped conversions, cross-kind) is returned as Subst_Unhandled, which the
// caller treats as a definite non-match.
subst_unify_constraint :: proc(
	c: ^CheckerContext,
	spec: ^Type,
	source: ^Type,
	subst: ^PolySubst,
) -> SubstResult {
	if source == nil || source == t_invalid {return Subst_Matched}
	if subst_source_is_template_instance(source, spec) {return Subst_Matched}
	sb := base_type(spec)
	tb := base_type(source)
	r: SubstResult
	if is_type_untyped(tb) {
		r = subst_unify(c, spec, default_type(source), subst)
	} else if sb.kind == Type_Struct || sb.kind == Type_Union {
		if tb == sb &&
		   ((tb.kind == Type_Struct && tb.Struct.polymorphic_parent == nil) ||
				   (tb.kind == Type_Union && tb.Union.polymorphic_parent == nil)) {
			return Subst_Matched
		}
		r = subst_unify(c, spec, source, subst) // record conformance keeps the Named types (match params)
	} else {
		r = subst_unify(c, sb, tb, subst) // general: base-typed structural match
	}
	return r == Subst_Matched ? Subst_Matched : Subst_Unhandled
}
subst_unify :: proc(
	c: ^CheckerContext,
	pattern: ^Type,
	source: ^Type,
	subst: ^PolySubst,
) -> SubstResult {
	if pattern == nil || source == nil {
		return Subst_Unhandled
	}
	#partial switch pattern.kind {
	case Type_Basic:
		if are_types_identical(pattern, source) {
			return Subst_Matched
		}
		return Subst_NoMatch
	case Type_Generic:
		if pattern.Generic.specialized != nil {
			// Constrained generic `$T/S`: match the constraint (binding its nested vars, e.g. `$U` in
			// `$T/Stack($U)` or `$T`/`$E` in `$P/proc($T)->$E`), then bind T.
			if subst_unify_constraint(
				   c,
				   pattern.Generic.specialized,
				   source,
				   subst,
			   ) !=
			   Subst_Matched {
				return Subst_Unhandled
			}
		}
		if poly_subst_bind_type(
			subst,
			poly_generic_entity(pattern),
			default_type(source),
		) {
			return Subst_Matched
		}
		return Subst_NoMatch
	case Type_Pointer:
		// A `^T` pattern also matches a `[^]T` source (the mutator allows ^<->[^] here). The subtype
		// check mirrors the mutator: allow_polymorphic for a pointer source, plain for a multi-pointer.
		src_elem: ^Type
		allow_poly := false
		if source.kind == Type_Pointer {
			src_elem = source.Pointer.elem
			allow_poly = true
		} else if source.kind == Type_MultiPointer {
			src_elem = source.MultiPointer.elem
		} else {
			return Subst_NoMatch
		}
		if base_type(pattern.Pointer.elem).kind == Type_Struct &&
		   check_is_assignable_to_using_subtype(
			   src_elem,
			   pattern.Pointer.elem,
			   0,
			   false,
			   allow_poly,
		   ) >
			   0 {
			// NOTE(bill): a subtype, e.g. `^Expr` for `$T/^Node`, which has nothing to bind unless the pattern is polymorphic
			return(
				is_type_polymorphic(pattern.Pointer.elem) ? Subst_Unhandled : Subst_Matched \
			)
		}
		return subst_unify(c, pattern.Pointer.elem, src_elem, subst)
	case Type_MultiPointer:
		src_elem: ^Type
		if source.kind == Type_MultiPointer {
			src_elem = source.MultiPointer.elem
		} else if source.kind == Type_Pointer {
			src_elem = source.Pointer.elem
		} else {
			return Subst_NoMatch
		}
		if base_type(pattern.MultiPointer.elem).kind == Type_Struct &&
		   check_is_assignable_to_using_subtype(
			   src_elem,
			   pattern.MultiPointer.elem,
		   ) >
			   0 {
			return(
				is_type_polymorphic(pattern.MultiPointer.elem) ? Subst_Unhandled : Subst_Matched \
			)
		}
		return subst_unify(c, pattern.MultiPointer.elem, src_elem, subst)
	case Type_Slice:
		if source.kind != Type_Slice {
			return Subst_NoMatch
		}
		return subst_unify(c, pattern.Slice.elem, source.Slice.elem, subst)
	case Type_DynamicArray:
		if source.kind != Type_DynamicArray {
			return Subst_NoMatch
		}
		return subst_unify(
			c,
			pattern.DynamicArray.elem,
			source.DynamicArray.elem,
			subst,
		)
	case Type_Map:
		if source.kind != Type_Map {
			return Subst_NoMatch
		}
		k := subst_unify(c, pattern.Map.key, source.Map.key, subst)
		if k != Subst_Matched {
			return k
		}
		return subst_unify(c, pattern.Map.value, source.Map.value, subst)
	case Type_Array:
		if source.kind == Type_Array {
			if pattern.Array.generic_count != nil {
				if pattern.Array.generic_count.Generic.specialized != nil {
					return Subst_Unhandled
				}
				ne := poly_generic_entity(pattern.Array.generic_count)
				if ne == nil {
					return Subst_Unhandled
				}
				if !poly_subst_bind_value(
					subst,
					ne,
					exact_value_i64(source.Array.count),
					t_untyped_integer,
				) {
					return Subst_NoMatch
				}
			} else if pattern.Array.count != source.Array.count {
				return Subst_NoMatch
			}
			return subst_unify(c, pattern.Array.elem, source.Array.elem, subst)
		} else if source.kind == Type_EnumeratedArray {
			if pattern.Array.generic_count == nil {
				return Subst_NoMatch
			}
			if pattern.Array.generic_count.Generic.specialized != nil {
				return Subst_Unhandled
			}
			ne := poly_generic_entity(pattern.Array.generic_count)
			if ne == nil {
				return Subst_Unhandled
			}
			if ne.kind != Entity_TypeName { 	// old only takes the enum branch when $N is unbound
				return Subst_NoMatch
			}
			if base_type(source.EnumeratedArray.index).kind != Type_Enum {
				return Subst_NoMatch
			}
			if !poly_subst_bind_enum_array(subst, ne, source) {
				return Subst_NoMatch
			}
			return subst_unify(
				c,
				pattern.Array.elem,
				source.EnumeratedArray.elem,
				subst,
			)
		}
		return Subst_Unhandled
	case Type_Matrix:
		if source.kind != Type_Matrix {
			return Subst_Unhandled
		}
		if pattern.Matrix.generic_row_count != nil {
			if pattern.Matrix.generic_row_count.Generic.specialized != nil {
				return Subst_Unhandled
			}
			re := poly_generic_entity(pattern.Matrix.generic_row_count)
			if re == nil {
				return Subst_Unhandled
			}
			if !poly_subst_bind_value(
				subst,
				re,
				exact_value_i64(source.Matrix.row_count),
				t_untyped_integer,
			) {
				return Subst_NoMatch
			}
		} else if pattern.Matrix.row_count != source.Matrix.row_count {
			return Subst_NoMatch
		}
		if pattern.Matrix.generic_column_count != nil {
			if pattern.Matrix.generic_column_count.Generic.specialized != nil {
				return Subst_Unhandled
			}
			ce := poly_generic_entity(pattern.Matrix.generic_column_count)
			if ce == nil {
				return Subst_Unhandled
			}
			if !poly_subst_bind_value(
				subst,
				ce,
				exact_value_i64(source.Matrix.column_count),
				t_untyped_integer,
			) {
				return Subst_NoMatch
			}
		} else if pattern.Matrix.column_count != source.Matrix.column_count {
			return Subst_NoMatch
		}
		return subst_unify(c, pattern.Matrix.elem, source.Matrix.elem, subst)
	case Type_SimdVector:
		if source.kind != Type_SimdVector {
			return Subst_Unhandled
		}
		if pattern.SimdVector.generic_count != nil {
			if pattern.SimdVector.generic_count.Generic.specialized != nil {
				return Subst_Unhandled
			}
			ne := poly_generic_entity(pattern.SimdVector.generic_count)
			if ne == nil {
				return Subst_Unhandled
			}
			if !poly_subst_bind_value(
				subst,
				ne,
				exact_value_i64(source.SimdVector.count),
				t_untyped_integer,
			) {
				return Subst_NoMatch
			}
		} else if pattern.SimdVector.count != source.SimdVector.count {
			return Subst_NoMatch
		}
		return subst_unify(
			c,
			pattern.SimdVector.elem,
			source.SimdVector.elem,
			subst,
		)
	case Type_Named:
		if !is_type_polymorphic(pattern) {
			if are_types_identical(pattern, source) {
				return Subst_Matched
			}
			return Subst_NoMatch
		}
		pb := base_type(pattern)
		sb := base_type(source)
		if pb.kind != sb.kind {
			return Subst_Unhandled
		}
		s_parent, t_parent: ^Type
		s_tuple, t_tuple: ^TypeTuple
		if pb.kind == Type_Struct {
			s_parent = pb.Struct.polymorphic_parent
			t_parent = sb.Struct.polymorphic_parent
			s_tuple = get_record_polymorphic_params(pb)
			t_tuple = get_record_polymorphic_params(sb)
		} else if pb.kind == Type_Union {
			s_parent = pb.Union.polymorphic_parent
			t_parent = sb.Union.polymorphic_parent
			s_tuple = get_record_polymorphic_params(pb)
			t_tuple = get_record_polymorphic_params(sb)
		} else {
			return Subst_Unhandled
		}
		if s_parent == nil ||
		   s_parent != t_parent ||
		   s_tuple == nil ||
		   t_tuple == nil {
			return Subst_Unhandled
		}
		if len(s_tuple.variables) != len(t_tuple.variables) {
			return Subst_NoMatch
		}
		for i in 0 ..< len(s_tuple.variables) {
			s_e := s_tuple.variables[i]
			t_e := t_tuple.variables[i]
			st := s_e.type
			if st.kind == Type_Generic {
				ge := poly_generic_entity(st)
				if ge == nil {
					return Subst_Unhandled
				}
				if st.Generic.specialized != nil {
					// Constrained record param `$T/S`: bind the nested vars of the constraint, then T.
					spec := st.Generic.specialized
					if !subst_source_is_template_instance(t_e.type, spec) {
						r := subst_unify(c, spec, t_e.type, subst)
						if r != Subst_Matched {
							return Subst_Unhandled
						}
					}
					if !poly_subst_bind_type(subst, ge, default_type(t_e.type)) {
						return Subst_NoMatch
					}
				} else if t_e.kind == Entity_Constant {
					// A record's polymorphic constant parameter, of any type (int, string, bool, ...).
					if !poly_subst_bind_value(subst, ge, t_e.Constant.value, t_e.type) {
						return Subst_NoMatch
					}
				} else {
					if !poly_subst_bind_type(subst, ge, default_type(t_e.type)) {
						return Subst_NoMatch
					}
				}
			} else {
				r := subst_unify(c, st, t_e.type, subst)
				if r != Subst_Matched {
					return r // NoMatch or Unhandled
				}
				// e.g. `M(1, 1, $T)` vs `M(3, 3, f64)`
				if s_e.kind == Entity_Constant &&
				   t_e.kind == Entity_Constant &&
				   !compare_exact_values(
						   Token_CmpEq,
						   s_e.Constant.value,
						   t_e.Constant.value,
					   ) {
					return Subst_NoMatch
				}
			}
		}
		return Subst_Matched
	case Type_Proc:
		if source.kind != Type_Proc {
			return Subst_NoMatch
		}
		if pattern.Proc.calling_convention != source.Proc.calling_convention ||
		   pattern.Proc.c_vararg != source.Proc.c_vararg ||
		   pattern.Proc.variadic != source.Proc.variadic ||
		   pattern.Proc.param_count != source.Proc.param_count ||
		   pattern.Proc.result_count != source.Proc.result_count {
			return Subst_NoMatch
		}
		for i: i32 = 0; i < pattern.Proc.param_count; i += 1 {
			r := subst_unify(
				c,
				pattern.Proc.params.Tuple.variables[i].type,
				source.Proc.params.Tuple.variables[i].type,
				subst,
			)
			if r != Subst_Matched {
				return Subst_Unhandled // param context allows assignability, defer to the mutator
			}
		}
		for i: i32 = 0; i < pattern.Proc.result_count; i += 1 {
			r := subst_unify(
				c,
				pattern.Proc.results.Tuple.variables[i].type,
				source.Proc.results.Tuple.variables[i].type,
				subst,
			)
			if r != Subst_Matched {
				return Subst_Unhandled
			}
		}
		return Subst_Matched
	case Type_Union:
		if source.kind != Type_Union {
			return Subst_NoMatch
		}
		if len(pattern.Union.variants) != len(source.Union.variants) {
			return Subst_NoMatch
		}
		for i in 0 ..< len(pattern.Union.variants) {
			r := subst_unify(
				c,
				pattern.Union.variants[i],
				source.Union.variants[i],
				subst,
			)
			if r != Subst_Matched {
				return Subst_Unhandled // variant context allows assignability, defer to the mutator
			}
		}
		return Subst_Matched
	case Type_SoaPointer:
		if source.kind != Type_SoaPointer {
			return Subst_Unhandled
		}
		if base_type(pattern.SoaPointer.elem).kind == Type_Struct &&
		   check_is_assignable_to_using_subtype(
			   source.SoaPointer.elem,
			   pattern.SoaPointer.elem,
			   0,
			   false,
			   true,
		   ) >
			   0 {
			return(
				is_type_polymorphic(pattern.SoaPointer.elem) ? Subst_Unhandled : Subst_Matched \
			)
		}
		return subst_unify(
			c,
			pattern.SoaPointer.elem,
			source.SoaPointer.elem,
			subst,
		)
	case Type_FixedCapacityDynamicArray:
		if source.kind != Type_FixedCapacityDynamicArray {
			return Subst_NoMatch
		}
		if pattern.FixedCapacityDynamicArray.generic_capacity != nil {
			if pattern.FixedCapacityDynamicArray.generic_capacity.Generic.specialized !=
			   nil {
				return Subst_Unhandled
			}
			ne := poly_generic_entity(
				pattern.FixedCapacityDynamicArray.generic_capacity,
			)
			if ne == nil {
				return Subst_Unhandled
			}
			if !poly_subst_bind_value(
				subst,
				ne,
				exact_value_i64(source.FixedCapacityDynamicArray.capacity),
				t_untyped_integer,
			) {
				return Subst_NoMatch
			}
		} else if pattern.FixedCapacityDynamicArray.capacity !=
		   source.FixedCapacityDynamicArray.capacity {
			return Subst_NoMatch
		}
		return subst_unify(
			c,
			pattern.FixedCapacityDynamicArray.elem,
			source.FixedCapacityDynamicArray.elem,
			subst,
		)
	case Type_EnumeratedArray:
		if source.kind != Type_EnumeratedArray {
			return Subst_NoMatch
		}
		if pattern.EnumeratedArray.op != Token_Invalid ||
		   source.EnumeratedArray.op != Token_Invalid {
			return Subst_Unhandled // range (`op`) form: currently never constructed; defer if it ever is
		}
		// `#sparse` arrays flow through here and are handled; is_sparse is carried in subst_apply.
		ir := subst_unify(
			c,
			pattern.EnumeratedArray.index,
			source.EnumeratedArray.index,
			subst,
		)
		if ir != Subst_Matched {
			return ir
		}
		return subst_unify(
			c,
			pattern.EnumeratedArray.elem,
			source.EnumeratedArray.elem,
			subst,
		)
	case Type_BitSet:
		if source.kind != Type_BitSet {
			return Subst_NoMatch
		}
		if !is_type_polymorphic(pattern.BitSet.elem) {
			if pattern.BitSet.upper != source.BitSet.upper ||
			   pattern.BitSet.lower != source.BitSet.lower {
				return Subst_NoMatch
			}
		}
		er := subst_unify(c, pattern.BitSet.elem, source.BitSet.elem, subst)
		if er != Subst_Matched {
			return er
		}
		if pattern.BitSet.underlying != nil {
			if source.BitSet.underlying == nil {
				return Subst_NoMatch
			}
			ur := subst_unify(
				c,
				pattern.BitSet.underlying,
				source.BitSet.underlying,
				subst,
			)
			if ur != Subst_Matched {
				return ur
			}
		}
		return Subst_Matched
	case Type_BitField:
		if source.kind != Type_BitField {
			return Subst_NoMatch
		}
		return subst_unify(
			c,
			pattern.BitField.backing_type,
			source.BitField.backing_type,
			subst,
		)
	case Type_Struct:
		if source.kind != Type_Struct {
			return Subst_NoMatch
		}
		if pattern.Struct.soa_kind != StructSoa_None ||
		   source.Struct.soa_kind != StructSoa_None {
			if pattern.Struct.soa_kind != source.Struct.soa_kind {
				return Subst_NoMatch
			}
			if pattern.Struct.soa_generic_count != nil {
				if pattern.Struct.soa_generic_count.Generic.specialized != nil {
					return Subst_Unhandled
				}
				ne := poly_generic_entity(pattern.Struct.soa_generic_count)
				if ne == nil {
					return Subst_Unhandled
				}
				if !poly_subst_bind_value(
					subst,
					ne,
					exact_value_i64(i64(source.Struct.soa_count)),
					t_untyped_integer,
				) {
					return Subst_NoMatch
				}
			} else if pattern.Struct.soa_count != source.Struct.soa_count {
				return Subst_NoMatch
			}
			return subst_unify(
				c,
				pattern.Struct.soa_elem,
				source.Struct.soa_elem,
				subst,
			)
		}
		// Anonymous struct with field-level polymorphism (e.g. `struct{x: $T, y: [2]T}`): match fields
		// positionally. Record subtyping is not attempted here, so it is left to the mutator.
		if pattern.Struct.is_raw_union != source.Struct.is_raw_union ||
		   pattern.Struct.is_packed != source.Struct.is_packed {
			return Subst_Unhandled
		}
		wait_for_record_signal(
			&pattern.Struct.fields_wait_signal,
			&pattern.Struct.checking_thread,
		)
		wait_for_record_signal(
			&source.Struct.fields_wait_signal,
			&source.Struct.checking_thread,
		)
		if len(pattern.Struct.fields) != len(source.Struct.fields) {
			return Subst_NoMatch
		}
		for i in 0 ..< len(pattern.Struct.fields) {
			pf := pattern.Struct.fields[i]
			sf := source.Struct.fields[i]
			if pf.token.string != sf.token.string {
				return Subst_NoMatch
			}
			if (sync.atomic_load(&pf.flags) & EntityFlags_IsSubtype) !=
			   (sync.atomic_load(&sf.flags) & EntityFlags_IsSubtype) {
				return Subst_NoMatch // a `using`/subtype field must match one on the source
			}
			r := subst_unify(c, pf.type, sf.type, subst)
			if r != Subst_Matched {
				return Subst_Unhandled // field context allows assignability/subtyping, defer to the mutator
			}
		}
		return Subst_Matched
	}
	return Subst_Unhandled
}
// Substitution-keyed instantiation lookup: find the already-generated record instantiation whose
// concrete parameters match `pattern`'s parameters under `subst`. Unlike find_polymorphic_record_entity
// this compares types/values directly (no call-site exprs), so it can be driven by a substitution.
// Caller holds the record's gen_types mutex.
find_polymorphic_record_by_subst :: proc(
	gt: ^GenTypesData,
	p_tuple: ^TypeTuple,
	subst: ^PolySubst,
) -> ^Entity {
	for e in gt.types {
		eb := base_type(e.type)
		e_tuple := get_record_polymorphic_params(eb)
		if e_tuple == nil || len(e_tuple.variables) != len(p_tuple.variables) {
			continue
		}
		match := true
		for i in 0 ..< len(p_tuple.variables) {
			pp := p_tuple.variables[i]
			ep := e_tuple.variables[i]
			pt := pp.type
			if pt != nil && pt.kind == Type_Generic {
				b := poly_subst_find(subst, poly_generic_entity(pt))
				if b == nil {
					match = false
					break
				}
				if b.kind == PolyBind_Value {
					if ep.kind != Entity_Constant ||
					   !compare_exact_values(Token_CmpEq, ep.Constant.value, b.value) {
						match = false
						break
					}
				} else if b.kind == PolyBind_Type {
					if ep.kind != Entity_TypeName ||
					   !are_types_identical(ep.type, b.type) {
						match = false
						break
					}
				} else {
					match = false
					break
				}
			} else if pp.kind == Entity_Constant && ep.kind == Entity_Constant {
				if !compare_exact_values(
					Token_CmpEq,
					pp.Constant.value,
					ep.Constant.value,
				) {
					match = false
					break
				}
			} else if pp.kind == Entity_TypeName && ep.kind == Entity_TypeName {
				if !are_types_identical(pp.type, ep.type) {
					match = false
					break
				}
			} else {
				match = false
				break
			}
		}
		if match {
			return e
		}
	}
	return nil
}
subst_apply_tuple :: proc(
	c: ^CheckerContext,
	pattern_tuple: ^Type,
	source_tuple: ^Type,
	subst: ^PolySubst,
) -> ^Type {
	t := alloc_type_tuple()
	n := len(pattern_tuple.Tuple.variables)
	vars := permanent_slice_make(^Entity, n)
	for i := 0; i < n; i += 1 {
		pe := pattern_tuple.Tuple.variables[i]
		se := source_tuple.Tuple.variables[i]
		nt := subst_apply(c, pe.type, se.type, subst)
		ne: ^Entity
		#partial switch pe.kind {
		case Entity_Constant:
			ne = alloc_entity_constant(pe.scope, pe.token, nt, pe.Constant.value)
		case Entity_TypeName:
			ne = alloc_entity_type_name(pe.scope, pe.token, nt, EntityState_Resolved)
		case:
			ne = alloc_entity_variable(pe.scope, pe.token, nt, EntityState_Resolved)
		}
		sync.atomic_store(&ne.flags, sync.atomic_load(&pe.flags))
		vars[i] = ne
	}
	t.Tuple.variables = vars
	t.Tuple.is_packed = pattern_tuple.Tuple.is_packed
	return t
}
subst_apply :: proc(
	c: ^CheckerContext,
	pattern: ^Type,
	source: ^Type,
	subst: ^PolySubst,
) -> ^Type {
	#partial switch pattern.kind {
	case Type_Basic:
		return pattern
	case Type_Generic:
		b := poly_subst_find(subst, poly_generic_entity(pattern))
		assert(b != nil && b.kind == PolyBind_Type)
		return b.type
	case Type_Pointer:
		// result keeps the pattern's pointer kind; source may be `^` or `[^]`
		src_elem :=
			source.kind == Type_MultiPointer ? source.MultiPointer.elem : source.Pointer.elem
		return alloc_type_pointer(
			subst_apply(c, pattern.Pointer.elem, src_elem, subst),
		)
	case Type_MultiPointer:
		src_elem :=
			source.kind == Type_Pointer ? source.Pointer.elem : source.MultiPointer.elem
		return alloc_type_multi_pointer(
			subst_apply(c, pattern.MultiPointer.elem, src_elem, subst),
		)
	case Type_SoaPointer:
		return alloc_type_soa_pointer(
			subst_apply(c, pattern.SoaPointer.elem, source.SoaPointer.elem, subst),
		)
	case Type_Slice:
		return alloc_type_slice(
			subst_apply(c, pattern.Slice.elem, source.Slice.elem, subst),
		)
	case Type_DynamicArray:
		return alloc_type_dynamic_array(
			subst_apply(
				c,
				pattern.DynamicArray.elem,
				source.DynamicArray.elem,
				subst,
			),
		)
	case Type_FixedCapacityDynamicArray:
		elem := subst_apply(
			c,
			pattern.FixedCapacityDynamicArray.elem,
			source.FixedCapacityDynamicArray.elem,
			subst,
		)
		cap := pattern.FixedCapacityDynamicArray.capacity
		if pattern.FixedCapacityDynamicArray.generic_capacity != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(
					pattern.FixedCapacityDynamicArray.generic_capacity,
				),
			)
			assert(b != nil && b.kind == PolyBind_Value)
			cap = poly_binding_count(b)
		}
		return alloc_type_fixed_capacity_dynamic_array(elem, cap, nil)
	case Type_Map:
		m := alloc_type(Type_Map)
		m.Map.key = subst_apply(c, pattern.Map.key, source.Map.key, subst)
		m.Map.value = subst_apply(c, pattern.Map.value, source.Map.value, subst)
		init_map_internal_types(m) // the mutator does this; without it codegen hits a t_invalid
		return m
	case Type_Array:
		if pattern.Array.generic_count != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(pattern.Array.generic_count),
			)
			assert(b != nil)
			if b.kind == PolyBind_EnumArray {
				ea := b.type // source EnumeratedArray captured at unify
				elem := subst_apply(
					c,
					pattern.Array.elem,
					ea.EnumeratedArray.elem,
					subst,
				)
				r := alloc_type_enumerated_array(
					elem,
					ea.EnumeratedArray.index,
					ea.EnumeratedArray.min_value,
					ea.EnumeratedArray.max_value,
					int(ea.EnumeratedArray.count),
					ea.EnumeratedArray.op,
				)
				sync.atomic_exchange(&r.flags, sync.atomic_load(&ea.flags))
				return r
			}
			assert(b.kind == PolyBind_Value)
			return alloc_type_array(
				subst_apply(c, pattern.Array.elem, source.Array.elem, subst),
				poly_binding_count(b),
				nil,
			)
		}
		return alloc_type_array(
			subst_apply(c, pattern.Array.elem, source.Array.elem, subst),
			pattern.Array.count,
			nil,
		)
	case Type_EnumeratedArray:
		elem := subst_apply(
			c,
			pattern.EnumeratedArray.elem,
			source.EnumeratedArray.elem,
			subst,
		)
		index := subst_apply(
			c,
			pattern.EnumeratedArray.index,
			source.EnumeratedArray.index,
			subst,
		)
		r := alloc_type_enumerated_array(
			elem,
			index,
			pattern.EnumeratedArray.min_value,
			pattern.EnumeratedArray.max_value,
			int(pattern.EnumeratedArray.count),
			pattern.EnumeratedArray.op,
		)
		r.EnumeratedArray.is_sparse = pattern.EnumeratedArray.is_sparse // alloc defaults this to false
		return r
	case Type_Matrix:
		elem := subst_apply(c, pattern.Matrix.elem, source.Matrix.elem, subst)
		rc := pattern.Matrix.row_count
		cc := pattern.Matrix.column_count
		if pattern.Matrix.generic_row_count != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(pattern.Matrix.generic_row_count),
			)
			assert(b != nil && b.kind == PolyBind_Value)
			rc = poly_binding_count(b)
		}
		if pattern.Matrix.generic_column_count != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(pattern.Matrix.generic_column_count),
			)
			assert(b != nil && b.kind == PolyBind_Value)
			cc = poly_binding_count(b)
		}
		return alloc_type_matrix(
			elem,
			rc,
			cc,
			nil,
			nil,
			pattern.Matrix.is_row_major,
		)
	case Type_SimdVector:
		elem := subst_apply(
			c,
			pattern.SimdVector.elem,
			source.SimdVector.elem,
			subst,
		)
		count := pattern.SimdVector.count
		if pattern.SimdVector.generic_count != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(pattern.SimdVector.generic_count),
			)
			assert(b != nil && b.kind == PolyBind_Value)
			count = poly_binding_count(b)
		}
		return alloc_type_simd_vector(count, elem, nil)
	case Type_Proc:
		// Reproduce the mutator: keep the pattern's proc properties, substitute param/result types.
		r := alloc_type(Type_Proc)
		r.Proc = pattern.Proc
		r.Proc.params =
			pattern.Proc.params != nil ? subst_apply_tuple(c, pattern.Proc.params, source.Proc.params, subst) : nil
		r.Proc.results =
			pattern.Proc.results != nil ? subst_apply_tuple(c, pattern.Proc.results, source.Proc.results, subst) : nil
		r.Proc.is_polymorphic = false
		r.Proc.is_poly_specialized = false
		return r
	case Type_Union:
		r := alloc_type(Type_Union)
		r.Union.node = pattern.Union.node
		r.Union.scope = pattern.Union.scope
		r.Union.custom_align = pattern.Union.custom_align
		r.Union.kind = pattern.Union.kind
		sync.atomic_store(
			&r.Union.variant_block_size,
			sync.atomic_load(&pattern.Union.variant_block_size),
		)
		sync.atomic_store(
			&r.Union.tag_size,
			sync.atomic_load(&pattern.Union.tag_size),
		)
		n := len(pattern.Union.variants)
		vars := permanent_slice_make(^Type, n)
		for i := 0; i < n; i += 1 {
			vars[i] = subst_apply(
				c,
				pattern.Union.variants[i],
				source.Union.variants[i],
				subst,
			)
		}
		r.Union.variants = vars
		wait_signal_set(&r.Union.variants_wait_signal)
		wait_signal_set(&r.Union.polymorphic_wait_signal)
		return r
	case Type_BitSet:
		// bit_set has source-derived bounds/underlying; unify has verified the structural match, so the
		// resolved type is the (already concrete) source.
		return source
	case Type_BitField:
		backing := subst_apply(
			c,
			pattern.BitField.backing_type,
			source.BitField.backing_type,
			subst,
		)
		r := alloc_type_bit_field()
		r.BitField.backing_type = backing
		r.BitField.fields = pattern.BitField.fields
		r.BitField.tags = pattern.BitField.tags
		r.BitField.bit_sizes = pattern.BitField.bit_sizes
		r.BitField.bit_offsets = pattern.BitField.bit_offsets
		r.BitField.scope = pattern.BitField.scope
		r.BitField.node = pattern.BitField.node
		// The backing-size check is deferred from check_bit_field_type for a polymorphic backing; run it
		// now that the backing is concrete.
		if !c.no_polymorphic_errors &&
		   !c.hide_polymorphic_errors &&
		   !is_type_polymorphic(backing) {
			total: u64 = 0
			for bs in r.BitField.bit_sizes {
				total += u64(bs)
			}
			maximum := 8 * u64(type_size_of(backing))
			if total > maximum {
				s := type_to_string(backing)
				error(
					pattern.BitField.node,
					"The total bit size of a bit_field's fields (%d) must fit into its backing type's (%s) bit size of %d",
					total,
					strings.to_string(s),
					maximum,
				)
				gb_string_free(s)
			}
		}
		return r
	case Type_Struct:
		if pattern.Struct.soa_kind == StructSoa_None {
			// Anonymous field-polymorphic struct: unify matched fields positionally, so the resolved
			// type is the (already concrete) source.
			return source
		}
		elem := subst_apply(
			c,
			pattern.Struct.soa_elem,
			source.Struct.soa_elem,
			subst,
		)
		count := i64(pattern.Struct.soa_count)
		if pattern.Struct.soa_generic_count != nil {
			b := poly_subst_find(
				subst,
				poly_generic_entity(pattern.Struct.soa_generic_count),
			)
			assert(b != nil && b.kind == PolyBind_Value)
			count = poly_binding_count(b)
		}
		#partial switch pattern.Struct.soa_kind {
		case StructSoa_Fixed:
			return make_soa_struct_fixed(
				c,
				nil,
				pattern.Struct.node,
				elem,
				count,
				nil,
			)
		case StructSoa_Slice:
			return make_soa_struct_slice(c, nil, pattern.Struct.node, elem)
		case StructSoa_Dynamic:
			return make_soa_struct_dynamic_array(c, nil, pattern.Struct.node, elem)
		case StructSoa_FixedCapacityDynamic:
			return make_soa_struct_fixed_capacity_dynamic_array(
				c,
				nil,
				pattern.Struct.node,
				elem,
				count,
				nil,
			)
		}
		panic("subst_apply: unhandled soa struct kind")
	case Type_Named:
		if !is_type_polymorphic(pattern) {
			return pattern
		}
		pb := base_type(pattern)
		orig: ^Type = nil
		p_tuple := get_record_polymorphic_params(pb)
		if pb.kind == Type_Struct {
			orig = pb.Struct.polymorphic_parent
		} else if pb.kind == Type_Union {
			orig = pb.Union.polymorphic_parent
		}
		assert(orig != nil && p_tuple != nil)

		// If the source is already a concrete instantiation of this same record, use it directly. This
		// is both faster and handles records whose polymorphic argument is itself a compound type (e.g.
		// `Pair([2]$T)` or `Pair([E]$T)`), which the substitution-based lookup below cannot reconstruct
		// (its parameter is an array, not a bare `$T`).
		if source != nil && !is_type_polymorphic(source) {
			sb := base_type(source)
			sorig :=
				sb.kind == Type_Struct ? sb.Struct.polymorphic_parent : sb.kind == Type_Union ? sb.Union.polymorphic_parent : nil
			if sorig != nil && sorig == orig {
				return source
			}
		}

		gt := ensure_polymorphic_record_entity_has_gen_types(c, orig)
		mutex_lock(&gt.mutex)
		found := find_polymorphic_record_by_subst(gt, p_tuple, subst)
		mutex_unlock(&gt.mutex)
		if found == nil {
			fmt.assertf(
				false,
				"subst_apply: no instantiation found for '%s'",
				strings.to_string(type_to_string(pattern)),
			)
		}
		return found.type
	}
	panic("subst_apply: unhandled kind")
}
// Bind each poly-scope entity to its substitution value, replacing the side effects the in-place
// mutation used to perform (polymorphic_assign_index's entity flip, the $T node rewrite, the
// enum-array alias). Used when the substitution is authoritative for a pattern.
subst_bind_entities :: proc(subst: ^PolySubst) {
	for &b in subst.items {
		e := b.key
		switch b.kind {
		case PolyBind_Type:
			e.type = b.type
		case PolyBind_Value:
			e.kind = Entity_Constant
			e.Constant.value = b.value
			e.type = b.value_type
		case PolyBind_EnumArray:
			e.kind = Entity_TypeName
			e.TypeName.is_type_alias = true
			e.type = b.type.EnumeratedArray.index
		}
	}
}
// Specialization-conformance check for a `$T: Constraint` record/proc parameter: does `type` conform
// to `specialization`, binding the constraint's nested vars when modify_type? Handled entirely by the
// substitution engine (subst_unify_constraint). A non-match is a definite non-conformance; if the engine
// is ever incomplete for some constraint the result is a loud "does not satisfy constraint" error at the
// call site, never a silent miscompile.
subst_check_specialization :: proc(
	ctx: ^CheckerContext,
	specialization: ^Type,
	type: ^Type,
	modify_type: bool,
) -> bool {
	if type == nil || type == t_invalid {
		return true
	}
	sub: PolySubst
	sub.items.allocator = heap_allocator()
	defer delete(sub.items)
	if subst_unify_constraint(ctx, specialization, type, &sub) == Subst_Matched {
		if modify_type {
			subst_bind_entities(&sub)
		}
		return true
	}
	return false
}
// Match `source` against the polymorphic `pattern` with the substitution engine. When they unify and
// `modify_type` is set, bind the captured poly-scope entities (the side effect the old in-place matcher
// produced); returns whether they unified. This is the subst-based replacement for the overload-scoring
// use of is_polymorphic_type_assignable. Exposed as a plain bool for earlier unity-build translation units.
subst_poly_assignable :: proc(
	c: ^CheckerContext,
	pattern: ^Type,
	source: ^Type,
	modify_type: bool,
) -> bool {
	subst: PolySubst
	subst.items.allocator = heap_allocator()
	defer delete(subst.items)
	if subst_unify(c, pattern, source, &subst) == Subst_Matched {
		if modify_type {
			subst_bind_entities(&subst)
		}
		return true
	}
	return false
}
ast_is_context_free_constant :: proc(e: ^Ast) -> bool {
	if e == nil {
		return false
	}
	e := unparen_expr(e)
	if e == nil {
		return false
	}
	#partial switch e.kind {
	case Ast_BasicLit:
		return true
	case Ast_UnaryExpr:
		return ast_is_context_free_constant(e.UnaryExpr.expr)
	case Ast_BinaryExpr:
		return(
			ast_is_context_free_constant(e.BinaryExpr.left) &&
			ast_is_context_free_constant(e.BinaryExpr.right) \
		)
	}
	return false
}
context_free_constant_type :: proc(ctx: ^CheckerContext, e: ^Ast) -> ^Type {
	if !ast_is_context_free_constant(e) {
		return nil
	}
	o: Operand
	trial := clone_ast(e)
	muted_before := error_mute_count()
	begin_error_mute()
	check_expr(ctx, &o, trial)
	end_error_mute()
	if o.mode == Addressing_Invalid ||
	   o.type == nil ||
	   o.type == t_invalid ||
	   error_mute_count() != muted_before {
		return nil
	}
	t := default_type(o.type)
	if t == nil || t == t_invalid || is_type_polymorphic(t) {
		return nil
	}
	return t
}
poly_array_source_from_compound_lit :: proc(
	ctx: ^CheckerContext,
	poly_type: ^Type,
	expr: ^Ast,
) -> ^Type {
	expr := expr
	if expr == nil {
		return nil
	}
	expr = unparen_expr(expr)
	if expr == nil ||
	   expr.kind != Ast_CompoundLit ||
	   expr.CompoundLit.type != nil {
		return nil
	}

	bt := base_type(poly_type)
	elem_pattern: ^Type
	generic_count := false
	#partial switch bt.kind {
	case Type_Array:
		if bt.Array.generic_count != nil {
			if bt.Array.generic_count.Generic.specialized != nil {
				return nil // a constrained count `$N/...` is out of scope
			}
			generic_count = true // `[$N]...` binds N to the literal's element count
		}
		elem_pattern = bt.Array.elem
	case Type_Slice:
		elem_pattern = bt.Slice.elem
	case Type_DynamicArray:
		elem_pattern = bt.DynamicArray.elem
	case:
		return nil
	}

	// A polymorphic element must be a bare `$T` (unambiguous element determination); otherwise the only
	// thing left to determine is a polymorphic count.
	elem_is_poly := is_type_polymorphic(elem_pattern)
	if elem_is_poly {
		if elem_pattern.kind != Type_Generic ||
		   elem_pattern.Generic.specialized != nil {
			return nil
		}
	} else if !generic_count {
		return nil
	}

	elems := expr.CompoundLit.elems
	if len(elems) == 0 {
		return nil // `{}` determines neither an element type nor a meaningful count
	}

	elem_type := elem_is_poly ? nil : elem_pattern
	if elem_is_poly {
		// Determine the element type from the (homogeneous, context-free) elements.
		for e in elems {
			et := context_free_constant_type(ctx, e)
			if et == nil {
				return nil
			}
			if elem_type == nil {
				elem_type = et
			} else if !are_types_identical(elem_type, et) {
				return nil // non-homogeneous: fall back to the explicit-type error
			}
		}
		if elem_type == nil {
			return nil
		}
	} else {
		// NOTE(bill): Count-only (`[$N]ConcreteElem`): the element content is validated later by materialize
		for e in elems {
			ue := unparen_expr(e)
			if ue != nil && ue.kind == Ast_FieldValue {
				return nil
			}
		}
	}

	source: ^Type
	#partial switch bt.kind {
	case Type_Array:
		count := generic_count ? i64(len(elems)) : bt.Array.count
		source = alloc_type_array(elem_type, count, nil)
	case Type_Slice:
		source = alloc_type_slice(elem_type)
	case Type_DynamicArray:
		source = alloc_type_dynamic_array(elem_type)
	}
	return source
}
poly_record_source_from_compound_lit :: proc(
	ctx: ^CheckerContext,
	poly_type: ^Type,
	expr: ^Ast,
) -> ^Type {
	expr := unparen_expr(expr)
	if expr == nil ||
	   expr.kind != Ast_CompoundLit ||
	   expr.CompoundLit.type != nil {
		return nil
	}
	bt := base_type(poly_type)
	if bt.kind != Type_Struct || bt.Struct.polymorphic_parent == nil {
		return nil
	}
	original_type := bt.Struct.polymorphic_parent
	ob := base_type(original_type)
	params := get_record_polymorphic_params(bt)
	if params == nil || ob.kind != Type_Struct || ob.Struct.node == nil {
		return nil
	}
	elems := expr.CompoundLit.elems
	if len(elems) == 0 {
		return nil
	}
	if ob.Struct.node.kind != Ast_StructType {
		fmt.assertf(
			false,
			"expected '%s' got '%s'",
			ast_strings[Ast_StructType],
			ast_strings[ob.Struct.node.kind],
		)
	}
	st := &ob.Struct.node.StructType

	bound := temporary_alloc_array(^Type, len(params.variables))
	position := 0
	for field in st.fields {
		if field.kind != Ast_Field {
			continue
		}
		if field.kind != Ast_Field {
			fmt.assertf(
				false,
				"expected '%s' got '%s'",
				ast_strings[Ast_Field],
				ast_strings[field.kind],
			)
		}
		f := &field.Field
		field_type := unparen_expr(f.type)
		for name in f.names {
			value: ^Ast
			for i in 0 ..< len(elems) {
				elem := elems[i]
				if elem.kind == Ast_FieldValue {
					key := elem.FieldValue.field
					if key.kind == Ast_Ident &&
					   name.kind == Ast_Ident &&
					   key.Ident.token.string == name.Ident.token.string {
						value = elem.FieldValue.value
					}
				} else if i == position {
					value = elem
				}
			}
			position += 1

			if value == nil || field_type == nil || field_type.kind != Ast_Ident {
				continue
			}
			param_index := -1
			for j in 0 ..< len(params.variables) {
				p := params.variables[j]
				if p.kind == Entity_TypeName &&
				   p.token.string == field_type.Ident.token.string {
					param_index = j
				}
			}
			if param_index < 0 {
				continue
			}
			t := context_free_constant_type(ctx, value)
			if t == nil {
				return nil
			}
			if bound[param_index] == nil {
				bound[param_index] = t
			} else if !are_types_identical(bound[param_index], t) {
				return nil
			}
		}
	}

	operands := make(
		[dynamic]Operand,
		len(params.variables),
		permanent_allocator(),
	)
	for j in 0 ..< len(params.variables) {
		p := params.variables[j]
		o: Operand
		o.expr = expr
		if p.kind == Entity_TypeName {
			o.mode = Addressing_Type
			o.type = p.type
			if is_type_polymorphic(p.type) {
				if p.type.kind != Type_Generic || bound[j] == nil {
					return nil
				}
				o.type = bound[j]
			}
		} else if p.kind == Entity_Constant && !is_type_polymorphic(p.type) {
			o.mode = Addressing_Constant
			o.type = p.type
			o.value = p.Constant.value
		} else {
			return nil
		}
		operands[j] = o
	}

	return instantiate_polymorphic_record(ctx, original_type, operands, expr)
}
determine_type_from_polymorphic :: proc(
	ctx: ^CheckerContext,
	poly_type: ^Type,
	operand: Operand,
) -> ^Type {
	modify_type := !ctx.no_polymorphic_errors
	show_error := modify_type && !ctx.hide_polymorphic_errors
	if !is_operand_value(operand) {
		if operand.deferred_untyped_arg && modify_type {
			source := poly_array_source_from_compound_lit(
				ctx,
				poly_type,
				operand.expr,
			)
			if source == nil {
				source = poly_record_source_from_compound_lit(
					ctx,
					poly_type,
					operand.expr,
				)
			}
			if source != nil {
				subst: PolySubst
				subst.items.allocator = heap_allocator()
				defer delete(subst.items)
				if subst_unify(ctx, poly_type, source, &subst) == Subst_Matched {
					applied := subst_apply(ctx, poly_type, source, &subst)
					subst_bind_entities(&subst)
					return applied
				}
			}
		}
		if operand.deferred_untyped_arg && !modify_type {
			// Probe pass (procedure-group candidate pre-check): a deferred untyped argument carries no
			// type yet, so it cannot constrain this parameter. Treat it as a match and let the real
			// binding pass resolve the parameter from the other arguments. If the parameter is left
			// polymorphic there (nothing else determines it), that pass fails, as it should.
			return poly_type
		}
		if show_error {
			begin_error_block()
			defer end_error_block()

			pts := type_to_string(poly_type)
			defer gb_string_free(pts)
			if operand.deferred_untyped_arg {
				// An untyped argument (`{...}`, `.Member`, a both-untyped ternary) whose type is not
				// pinned by any other argument, so the polymorphic type cannot be inferred from it.
				set_caret_label("untyped; its type cannot be determined here")
				error(
					operand.expr,
					"Cannot infer the polymorphic type '%s' from this argument",
					strings.to_string(pts),
				)
				error_line(
					"\tname the type explicitly (e.g. 'T{...}'), or determine '%s' from another argument\n",
					strings.to_string(pts),
				)
			} else {
				ots := type_to_string(operand.type, true)
				defer gb_string_free(ots)
				error(
					operand.expr,
					"Cannot determine polymorphic type from parameter: '%s' to '%s'",
					strings.to_string(ots),
					strings.to_string(pts),
				)
				if operand.mode == Addressing_Type {
					error_line(
						"\tSuggestion: Are you trying to pass a type to a value parameter?\n",
					)
				}
			}
		}
		return t_invalid
	}

	{
		subst: PolySubst
		subst.items.allocator = heap_allocator()
		defer delete(subst.items)
		if subst_unify(ctx, poly_type, operand.type, &subst) == Subst_Matched {
			if modify_type {
				applied := subst_apply(ctx, poly_type, operand.type, &subst)
				subst_bind_entities(&subst)
				return applied
			}
			return poly_type // probe: matched, no construction/binding needed
		}
	}
	if show_error {
		begin_error_block()
		defer end_error_block()
		pts := type_to_string(poly_type)
		ots := type_to_string(operand.type, true)
		defer gb_string_free(pts)
		defer gb_string_free(ots)
		if poly_type.kind == Type_Generic && poly_type.Generic.specialized != nil {
			// Constrained generic (`$T/Constraint`): the argument's type does not satisfy the constraint.
			cs := type_to_string(poly_type.Generic.specialized)
			cl := gb_string_append_fmt(
				gb_string_make(heap_allocator(), ""),
				"'%s' is not a '%s'",
				strings.to_string(ots),
				strings.to_string(cs),
			)
			set_caret_label(cstring(raw_data(cl.buf)))
			error(
				operand.expr,
				"Argument's type '%s' does not satisfy the polymorphic constraint '%s'",
				strings.to_string(ots),
				strings.to_string(cs),
			)
			gb_string_free(cl)
			gb_string_free(cs)
		} else {
			error(
				operand.expr,
				"Cannot determine polymorphic type from parameter: '%s' to '%s'",
				strings.to_string(ots),
				strings.to_string(pts),
			)
		}

		pt := poly_type
		for pt != nil && pt.kind == Type_Generic && pt.Generic.specialized != nil {
			pt = pt.Generic.specialized
		}
		if is_type_slice(pt) &&
		   (is_type_dynamic_array(operand.type) || is_type_array(operand.type)) {
			expr := unparen_expr(operand.expr)
			if expr.kind == Ast_CompoundLit {
				es := type_to_string(base_any_array_type(operand.type))
				error_line(
					"\tSuggestion: Try using a slice compound literal instead '[]%s{...}'\n",
					strings.to_string(es),
				)
				gb_string_free(es)
			} else {
				os := expr_to_string(operand.expr)
				error_line(
					"\tSuggestion: Try slicing the value with '%s[:]'\n",
					strings.to_string(os),
				)
				gb_string_free(os)
			}
		} else if is_type_pointer(poly_type) {
			if subst_poly_assignable(
				ctx,
				type_deref(poly_type),
				operand.type,
				/*modify_type*/
				false,
			) {
				os := expr_to_string(operand.expr)
				error_line(
					"\tSuggestion: Did you mean '&%s'?\n",
					strings.to_string(os),
				)
				gb_string_free(os)
			}
		}
	}
	return t_invalid
}
poly_operands_with_definite_types :: proc(
	c: ^CheckerContext,
	pt: ^TypeProc,
	operands: [dynamic]Operand,
) -> [dynamic]Operand {
	result: [dynamic]Operand
	if pt.params == nil {
		return result
	}
	params := pt.params.Tuple.variables
	n := min(len(params), len(operands))

	any_untyped := false
	for i in 0 ..< n {
		if is_untyped_declaring_generic(i, params, operands) {
			any_untyped = true
			break
		}
	}
	if !any_untyped {
		return result
	}

	subst: PolySubst
	subst.items.allocator = temporary_allocator()
	for i in 0 ..< n {
		p := params[i]
		o := &operands[i]
		definite := false
		if p.kind == Entity_TypeName {
			definite = o.mode == Addressing_Type
		} else if p.kind == Entity_Variable {
			definite =
				!o.deferred_untyped_arg &&
				is_operand_value(o^) &&
				is_type_typed(o.type)
		}
		if !definite ||
		   !is_type_polymorphic(p.type) ||
		   is_type_polymorphic(o.type) {
			continue
		}
		one: PolySubst
		one.items.allocator = temporary_allocator()
		if subst_unify(c, p.type, o.type, &one) == Subst_Matched {
			for &b in one.items {
				poly_subst_add(&subst, b.key, b)
			}
		}
	}

	for i in 0 ..< n {
		if !is_untyped_declaring_generic(i, params, operands) {
			continue
		}
		b := poly_subst_find(&subst, poly_generic_entity(params[i].type))
		if b == nil || b.kind != PolyBind_Type {
			continue
		}
		if !operands[i].deferred_untyped_arg &&
		   are_types_identical(b.type, default_type(operands[i].type)) {
			continue
		}
		if raw_data(result) == nil {
			result = make([dynamic]Operand, len(operands), temporary_allocator())
			copy(result[:], operands[:])
		}
		bound := Operand {
			mode = Addressing_Value,
		}
		bound.type = b.type
		bound.expr = operands[i].expr
		result[i] = bound
	}
	return result

	is_untyped_declaring_generic :: proc(
		i: int,
		params: []^Entity,
		operands: [dynamic]Operand,
	) -> bool {
		p := params[i]
		o := &operands[i]
		if p.kind != Entity_Variable || p.type.kind != Type_Generic {
			return false
		}
		if !o.deferred_untyped_arg &&
		   !(is_operand_value(o^) && is_type_untyped(o.type)) {
			return false
		}

		// NOTE(bill): `$T` is written after the names of the parameters it declares
		te := poly_generic_entity(p.type)
		if te == nil || token_pos_cmp(te.token.pos, p.token.pos) <= 0 {
			return false
		}
		for k in 0 ..< i {
			if params[k].type == p.type {
				return false
			}
		}
		return true
	}
}
is_expr_from_a_parameter :: proc(ctx: ^CheckerContext, expr: ^Ast) -> bool {
	if expr == nil {
		return false
	}
	expr := unparen_expr(expr)
	if expr.kind == Ast_SelectorExpr {
		lhs := expr.SelectorExpr.expr
		return is_expr_from_a_parameter(ctx, lhs)
	} else if expr.kind == Ast_Ident {
		x: Operand
		e := check_ident(ctx, &x, expr, nil, nil, true)
		assert(e != nil)

		if (sync.atomic_load(&e.flags) & EntityFlag_Param) != 0 {
			return true
		}
	}
	return false
}
is_caller_expression :: proc(expr: ^Ast) -> bool {
	if expr.kind == .Ast_BasicDirective &&
	   expr.BasicDirective.name.string == "caller_expression" {
		return true
	}

	call := unparen_expr(expr)
	if call.kind != .Ast_CallExpr {
		return false
	}

	ce := &call.CallExpr
	if ce.proc_.kind != .Ast_BasicDirective {
		return false
	}

	bd := &ce.proc_.BasicDirective
	name := bd.name.string
	return name == "caller_expression"
}
handle_parameter_value :: proc(
	ctx: ^CheckerContext,
	in_type: ^Type,
	out_type_: ^^Type,
	expr: ^Ast,
	allow_caller_location: bool,
	allow_polymorphic_type: bool = false,
) -> ParameterValue {
	expr := expr
	param_value: ParameterValue
	param_value.original_ast_expr = expr
	if expr == nil {
		return param_value
	}
	o: Operand

	if allow_caller_location &&
	   expr.kind == .Ast_BasicDirective &&
	   expr.BasicDirective.name.string == "caller_location" {
		init_core_source_code_location(ctx.checker)
		param_value.kind = .ParameterValue_Location
		o.type = t_source_code_location
		o.mode = .Addressing_Value
		o.expr = expr

		if in_type != nil {
			check_assignment(ctx, &o, in_type, "parameter value")
		}
	} else if is_caller_expression(expr) {
		if expr.kind != .Ast_BasicDirective {
			check_builtin_procedure_directive(ctx, &o, expr, t_string)
		}

		param_value.kind = .ParameterValue_Expression
		o.type = t_string
		o.mode = .Addressing_Value
		o.expr = expr

		if in_type != nil {
			check_assignment(ctx, &o, in_type, "parameter value")
		}
	} else {
		expr = unparen_expr(expr)
		if expr != nil && expr.kind == .Ast_Uninit {
			error(expr, "Default parameter cannot be ---")
		} else if in_type != nil {
			check_expr_with_type_hint(ctx, &o, expr, in_type)
		} else {
			check_expr(ctx, &o, expr)
		}

		if in_type != nil {
			check_assignment(ctx, &o, in_type, "parameter value")
		} else if out_type_ != nil &&
		   o.mode != .Addressing_Invalid &&
		   is_type_untyped(o.type) &&
		   !is_type_untyped_nil(o.type) {
			convert_to_typed(ctx, &o, default_type(o.type))
		}

		if is_operand_nil(o) {
			param_value.kind = .ParameterValue_Nil
		} else if o.mode != .Addressing_Constant {
			if expr.kind == .Ast_ProcLit {
				param_value.kind = .ParameterValue_Constant
				param_value.value = exact_value_procedure(expr)
			} else {
				e := entity_from_expr(o.expr)

				if e != nil {
					if e.kind == .Entity_Procedure {
						param_value.kind = .ParameterValue_Constant
						param_value.value = exact_value_procedure(sync.atomic_load(&e.identifier))
						param_value.proc_entity = e
						add_entity_use(ctx, sync.atomic_load(&e.identifier), e)
					} else {
						if sync.atomic_load(&e.flags) & EntityFlag_Param != 0 {
							error(expr, "Default parameter cannot be another parameter")
						} else {
							if is_expr_from_a_parameter(ctx, expr) {
								error(expr, "Default parameter cannot be another parameter")
							} else {
								param_value.kind = .ParameterValue_Value
								param_value.ast_value = expr
								add_entity_use(ctx, sync.atomic_load(&e.identifier), e)
							}
						}
					}
				} else if allow_caller_location && o.mode == .Addressing_Context {
					param_value.kind = .ParameterValue_Value
					param_value.ast_value = expr
				} else if o.value.kind != .ExactValue_Invalid {
					param_value.kind = .ParameterValue_Constant
					param_value.value = o.value
				} else {
					s := expr_to_string(o.expr)
					error(
						expr,
						"Default parameter must be a constant, got %s",
						strings.to_string(s),
					)
					gb_string_free(s)
				}
			}
		} else {
			if o.value.kind != .ExactValue_Invalid {
				param_value.kind = .ParameterValue_Constant
				param_value.value = o.value
			} else {
				s := expr_to_string(o.expr)
				error(
					o.expr,
					"Invalid constant parameter, got '%s'",
					strings.to_string(s),
				)
				// error(o.expr, "Invalid constant parameter, got '%s' %d %d", s, o.mode, o.value.kind);
				gb_string_free(s)
			}
		}
	}

	if out_type_ != nil {
		if in_type != nil {
			out_type_^ = in_type
		} else {
			t := default_type(o.type)
			declares_polymorphic_params := false
			if t != nil &&
			   t.kind == .Type_Proc &&
			   t.Proc.node != nil &&
			   t.Proc.node.kind == .Ast_ProcType {
				declares_polymorphic_params = t.Proc.node.ProcType.generic
			}
			if t != nil &&
			   (!allow_polymorphic_type || declares_polymorphic_params) &&
			   is_type_polymorphic(t) {
				str := type_to_string(t)
				error(
					expr,
					"Cannot determine parameter type from a non-specialized polymorphic type '%s'",
					strings.to_string(str),
				)
				gb_string_free(str)
			}
			out_type_^ = t
		}
	}

	return param_value
}
are_params_polymorphic :: proc(variables: []^Entity) -> bool {
	for e in variables {
		if e.kind != .Entity_Variable || is_type_polymorphic(e.type) {
			return true
		}
	}
	return false
}
check_get_params :: proc(
	ctx: ^CheckerContext,
	scope: ^Scope,
	_params: ^Ast,
	is_variadic_: ^bool,
	variadic_index_: ^int,
	success_: ^bool,
	specialization_count_: ^int,
	operands: ^[dynamic]Operand,
) -> ^Type {
	if _params == nil {
		return nil
	}

	success := true
	if _params.kind != Ast_FieldList {
		fmt.assertf(
			false,
			"expected '%s' got '%s'",
			ast_strings[Ast_FieldList],
			ast_strings[_params.kind],
		)
	}
	field_list := &_params.FieldList
	params := field_list.list

	if len(params) == 0 {
		if success_ != nil {success_^ = success}
		return nil
	}

	variable_count := 0
	for i in 0 ..< len(params) {
		field := params[i]
		if ast_node_expect(field, Ast_Field) {
			if field.kind != Ast_Field {
				fmt.assertf(
					false,
					"expected '%s' got '%s'",
					ast_strings[Ast_Field],
					ast_strings[field.kind],
				)
			}
			f := &field.Field
			variable_count += max(len(f.names), 1)
		}
	}
	min_variable_count := variable_count
	for i := len(params) - 1; i >= 0; i -= 1 {
		field := params[i]
		if field.kind == Ast_Field {
			f := &field.Field
			if f.default_value == nil {
				break
			}
			min_variable_count -= 1
		}
	}

	is_variadic := false
	variadic_index := -1
	is_c_vararg := false
	variables := make([dynamic]^Entity, 0, variable_count, permanent_allocator())
	field_group_index: i32 = -1

	entities_to_use := permanent_alloc_array(Entity, variable_count)
	entities_to_use_index := 0

	for i in 0 ..< len(params) {
		param := params[i]
		if param.kind != Ast_Field {
			continue
		}
		field_group_index += 1
		p := &param.Field
		type_expr := unparen_expr(p.type)
		type: ^Type
		default_value := unparen_expr(p.default_value)
		if operands != nil && default_value != nil {
			default_value = clone_ast(default_value)
		}
		param_value: ParameterValue

		is_type_param := false
		is_type_polymorphic_type := false
		detemine_type_from_operand := false
		specialization: ^Type

		is_using := (p.flags & FieldFlag_using) != 0

		feature_flags := check_feature_flags(ctx, param)

		if is_using && (feature_flags & OptInFeatureFlag_UsingStmt) == 0 {
			begin_error_block()
			defer end_error_block()
			error(
				param,
				"'using' has been disallowed as it is considered bad practice to use as a statement/procedure parameter outside of immediate refactoring",
			)
			error_line(
				"\tIf you do require it for refactoring purposes or legacy code, it can be enabled on a per-file basis with '#+feature using-stmt'\n",
			)
		}

		if type_expr == nil {
			allow_polymorphic_type :=
				operands == nil && are_params_polymorphic(variables[:])
			param_value = handle_parameter_value(
				ctx,
				nil,
				&type,
				default_value,
				true,
				allow_polymorphic_type,
			)
		} else {
			original_type_expr := type_expr
			if type_expr.kind == Ast_Ellipsis {
				type_expr = type_expr.Ellipsis.expr
				is_variadic = true
				variadic_index = len(variables)
				if len(p.names) != 1 {
					error(
						param,
						"Invalid AST: Invalid variadic parameter with multiple names",
					)
					success = false
				}

				if default_value != nil {
					error(type_expr, "A variadic parameter may not have a default value")
					success = false
				}

				assert(original_type_expr.kind == Ast_Ellipsis)
				type_expr = ast_array_type(
					Ast_file(type_expr),
					original_type_expr.Ellipsis.token,
					nil,
					type_expr,
				)
			}
			if type_expr.kind == Ast_TypeidType {
				tt := &type_expr.TypeidType
				if tt.specialization != nil {
					specialization = check_type(ctx, tt.specialization)
					if specialization == t_invalid {
						specialization = nil
					}

					if operands != nil {
						detemine_type_from_operand = true
						type = t_invalid
					} else {
						type = alloc_type_generic(
							ctx.scope,
							0,
							string_interner_insert(""),
							specialization,
						)
					}
				} else {
					type = t_typeid
				}
			} else {
				prev := ctx.allow_polymorphic_types
				if operands != nil {
					ctx.allow_polymorphic_types = true
				}

				type = check_type(ctx, type_expr)

				ctx.allow_polymorphic_types = prev

				if is_type_polymorphic(type) {
					is_type_polymorphic_type = true
				}
			}

			if default_value != nil {
				if type_expr != nil && type_expr.kind == Ast_TypeidType {
					error(type_expr, "A type parameter may not have a default value")
				} else if is_type_polymorphic(type) {
					// NOTE(bill): The parameter type is still polymorphic (`$T`, `[N]$T`, ...),
					// so the default value cannot be checked against it yet.
					// Evaluate it as a constant now without the assignment check.
					// It is validated against the concrete parameter type when the procedure is instantiated (which re-runs this with a non-polymorphic `type`).
					param_value = handle_parameter_value(
						ctx,
						nil,
						nil,
						default_value,
						true,
					)
				} else {
					param_value = handle_parameter_value(
						ctx,
						type,
						nil,
						default_value,
						true,
					)
				}
			}
		}

		if type == nil {
			error(param, "Invalid parameter type")
			type = t_invalid
		}
		if is_type_untyped(type) {
			if is_type_untyped_uninit(type) {
				error(param, "Cannot determine parameter type from ---")
			} else {
				error(param, "Cannot determine parameter type from a nil")
			}
			type = t_invalid
		}
		// if (is_type_empty_union(type)) {
		// 	gbString str = type_to_string(type);
		// 	error(param, "Invalid use of an empty union '%s'", str);
		// 	gb_string_free(str);
		// 	type = t_invalid;
		// }

		if is_type_polymorphic(type) {
			switch param_value.kind {
			case ParameterValue_Invalid, ParameterValue_Constant, ParameterValue_Nil:
			case ParameterValue_Location,
			     ParameterValue_Expression,
			     ParameterValue_Value:
				// Special case for polymorphic procedures as default values
				if param_value.ast_value != nil {
					e := entity_from_expr(param_value.ast_value)
					if e != nil &&
					   e.kind == Entity_Procedure &&
					   is_type_polymorphic(e.type) {
						// Allow polymorphic procedures as default parameter values
						// The type will be correctly determined at call site
						break
					}
				}
				str := type_to_string(type)
				error(
					params[i],
					"A default value for a parameter must not be a polymorphic constant type, got %s",
					strings.to_string(str),
				)
				gb_string_free(str)
			}
		}

		if (p.flags & FieldFlag_c_vararg) != 0 {
			if p.type == nil || p.type.kind != Ast_Ellipsis {
				error(param, "'#c_vararg' can only be applied to variadic type fields")
				p.flags &~= FieldFlag_c_vararg // Remove the flag
			} else {
				is_c_vararg = true
			}
		}

		for j in 0 ..< len(p.names) {
			name := p.names[j]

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

			if is_poly_name {
				if type_expr != nil && type_expr.kind == Ast_TypeidType {
					is_type_param = true
				} else {
					if param_value.kind != ParameterValue_Invalid {
						error(
							default_value,
							"Constant parameters cannot have a default value",
						)
						param_value.kind = ParameterValue_Invalid
					}
				}
			}

			param: ^Entity
			if is_type_param {
				if operands != nil {
					o := operands^[len(variables)]
					if o.mode == Addressing_Type {
						type = o.type
					} else {
						if !ctx.no_polymorphic_errors {
							error(o.expr, "Expected a type to assign to the type parameter")
						}
						success = false
						type = t_invalid
					}
					if is_type_polymorphic(type) {
						str := type_to_string(type)
						error(
							o.expr,
							"Cannot pass polymorphic type as a parameter, got '%s'",
							strings.to_string(str),
						)
						gb_string_free(str)
						success = false
						type = t_invalid
					}
					if is_type_untyped(default_type(type)) {
						str := type_to_string(type)
						error(
							o.expr,
							"Cannot determine type from the parameter, got '%s'",
							strings.to_string(str),
						)
						gb_string_free(str)
						success = false
						type = t_invalid
					}
					modify_type := !ctx.no_polymorphic_errors

					if specialization != nil &&
					   !subst_check_specialization(
							   ctx,
							   specialization,
							   type,
							   modify_type,
						   ) {
						if !ctx.no_polymorphic_errors {
							t := type_to_string(type)
							s := type_to_string(specialization)
							error(
								o.expr,
								"Cannot convert type '%s' to the specialization '%s'",
								strings.to_string(t),
								strings.to_string(s),
							)
							gb_string_free(s)
							gb_string_free(t)
						}
						success = false
						type = t_invalid
					}
				}

				if (p.flags & FieldFlag_const) != 0 {
					error(name, "'#const' can only be applied to variable fields")
					p.flags &~= FieldFlag_const
				}
				if (p.flags & FieldFlag_any_int) != 0 {
					error(name, "'#any_int' can only be applied to variable fields")
					p.flags &~= FieldFlag_any_int
				}
				if (p.flags & FieldFlag_no_broadcast) != 0 {
					error(name, "'#no_broadcast' can only be applied to variable fields")
					p.flags &~= FieldFlag_no_broadcast
				}
				if (p.flags & FieldFlag_by_ptr) != 0 {
					error(name, "'#by_ptr' can only be applied to variable fields")
					p.flags &~= FieldFlag_by_ptr
				}
				if (p.flags & FieldFlag_no_capture) != 0 {
					error(name, "'#no_capture' can only be applied to variable fields")
					p.flags &~= FieldFlag_no_capture
				}

				param_type := type
				if operands == nil && param_type == t_typeid {
					// NOTE(bill): In the generic signature, a `$T: typeid` without a specialization is its own
					// polymorphic type, as one with a specialization already is, so that `^T` or `[]T` elsewhere
					// in the signature remain polymorphic rather than becoming `^typeid` or `[]typeid`
					param_type = alloc_type_generic(
						ctx.scope,
						0,
						name.Ident.interned,
						nil,
					)
				}

				param = &entities_to_use[entities_to_use_index]
				entities_to_use_index += 1
				INTERNAL_ENTITY_INIT(
					param,
					Entity_TypeName,
					scope,
					name.Ident.token,
					param_type,
				)
				sync.atomic_store(&param.state, EntityState_Resolved)
				sync.atomic_store(
					&param.interned_name.value,
					name.Ident.interned.value,
				)
				sync.atomic_store(&param.interned_name_hash, name.Ident.hash)

				param.TypeName.is_type_alias = true
				if param_type != type {
					param_type.Generic.entity = param
				}
			} else {
				poly_const: ExactValue
				is_variadic_param := is_variadic && variadic_index == len(variables)

				if operands != nil && len(variables) < len(operands^) {
					op := operands^[len(variables)]
					if op.expr == nil {
						// NOTE(bill): 2019-03-30
						// This is just to add the error message to determine_type_from_polymorphic which
						// depends on valid position information
						op.expr = _params

						// NOTE(taylbr): Can still have valid type with null expr. Needed for resolving
						if op.mode == Addressing_Invalid || op.type == nil {
							op.mode = Addressing_Invalid
							op.type = t_invalid
						}
					}
					if is_type_polymorphic_type &&
					   is_variadic_param &&
					   !ctx.no_polymorphic_errors &&
					   (is_type_polymorphic(op.type) || is_type_untyped_nil(op.type)) {
						// NOTE(bill): The variadic arguments gave no element type, or there are none.
						// The call reports it, and the procedure is not generated with the type left polymorphic.
						success = false
					} else if is_type_polymorphic_type {
						type = determine_type_from_polymorphic(ctx, type, op)
						if type == t_invalid {
							success = false
						} else if !ctx.no_polymorphic_errors {
							// NOTE(bill): The type should be determined now and thus, no need to determine the type any more
							is_type_polymorphic_type = false
							proc_entity := entity_from_expr(op.expr)
							if proc_entity != nil && op.value.kind == ExactValue_Procedure {
								if is_type_polymorphic(proc_entity.type, false) {
									error(
										op.expr,
										"Cannot determine complete type of partial polymorphic procedure",
									)
								}
							}
						}
					}
					if is_poly_name {
						valid := false
						// NOTE: a polymorphic procedure passed to a `$f: proc(...)` parameter is specialized
						// to that parameter's type, and the specialization becomes the constant value
						specialized_proc_entity: ^Entity
						poly_proc_failed := false
						if is_type_proc(op.type) && is_type_polymorphic(op.type) {
							if is_type_proc(type) && !is_type_polymorphic(type) {
								ppd: PolyProcData
								if check_polymorphic_procedure_assignment(
									ctx,
									&op,
									type,
									op.expr,
									&ppd,
								) {
									specialized_proc_entity = ppd.gen_entity
									op.type = specialized_proc_entity.type
								}
							}
							if specialized_proc_entity == nil {
								// NOTE: the assignability check below reports the error
								valid = true
								success = false
								poly_proc_failed = true
							}
						}
						if !poly_proc_failed && is_type_proc(op.type) {
							expr := unparen_expr(op.expr)
							proc_entity := specialized_proc_entity
							if proc_entity == nil {
								proc_entity = strip_entity_wrapping(expr)
							}
							if proc_entity != nil && proc_entity.kind != Entity_Procedure {
								// NOTE: a variable or field of procedure type is not a constant
								proc_entity = nil
							}
							if proc_entity != nil {
								sync.atomic_or(&proc_entity.flags, EntityFlag_PolyConstArg)
								poly_const = exact_value_procedure(
									sync.atomic_load(&proc_entity.identifier) != nil ? sync.atomic_load(&proc_entity.identifier) : op.expr,
								)
								valid = true
							} else if expr.kind == Ast_ProcLit {
								poly_const = exact_value_procedure(expr)
								valid = true
							}
						}
						if !valid {
							if op.mode == Addressing_Constant {
								poly_const = op.value
								if poly_const.kind == ExactValue_Integer &&
								   is_type_float(type) {
									poly_const.kind = ExactValue_Float
									poly_const.value_float = big_int_to_f64(
										&poly_const.value_integer,
									)
								}
							} else {
								if !ctx.in_proc_group {
									error(
										op.expr,
										"Expected a constant value for this polymorphic name parameter, got %s",
										strings.to_string(expr_to_string(op.expr)),
									)
								}
								success = false
							}
						}
					}

					allow_array_programming := true
					if (p.flags & FieldFlag_no_broadcast) != 0 {
						allow_array_programming = false
					}

					// NOTE(bill): The operand of a variadic parameter only stands for its arguments.
					// Its type is a hint taken from them, e.g. `[]int` for an untyped `1` passed to `..f32`.
					// The arguments themselves are checked against the parameter after the procedure is generated.
					if type != t_invalid &&
					   !is_variadic_param &&
					   !check_is_assignable_to(ctx, &op, type, allow_array_programming) {
						ok := true
						if (p.flags & FieldFlag_any_int) != 0 {
							if op.type == nil {
								ok = false
							} else if (!is_type_integer(op.type) &&
								   !is_type_enum(op.type)) ||
							   (!is_type_integer(type) && !is_type_enum(type)) {
								ok = false
							} else if !check_is_castable_to(ctx, &op, type) {
								ok = false
							}
						}
						if !ok {
							success = false
							when false {
								got := type_to_string(op.type)
								expected := type_to_string(type)
								error(
									op.expr,
									"Cannot assigned type to parameter, got type '%s', expected '%s'",
									strings.to_string(got),
									strings.to_string(expected),
								)
								gb_string_free(expected)
								gb_string_free(got)
							}
						}
					}

					if is_type_untyped(default_type(type)) {
						str := type_to_string(type)
						error(
							op.expr,
							"Cannot determine type from the parameter, got '%s'",
							strings.to_string(str),
						)
						gb_string_free(str)
						success = false
						type = t_invalid
					}
				}

				if (p.flags & FieldFlag_no_alias) != 0 {
					// If type == t_invalid, we either already errored (and erroring again here is just log
					// noise) or we are rejecting a polymorphic proc group overload candidate.
					// If no_polymorphic_errors is set, we are speculatively checking a candidate and
					// erroring+stripping is premature: the chosen candidate will be re-checked with errors enabled,
					// so a true error isn't lost.
					if type != t_invalid &&
					   !is_type_internally_pointer_like(type) &&
					   !is_type_no_alias_data(type) &&
					   !ctx.no_polymorphic_errors {
						error(
							name,
							"'#no_alias' can only be applied to parameters of pointer-like, slice, string, dynamic array, or #soa slice or dynamic array types",
						)
						p.flags &~= FieldFlag_no_alias // Remove the flag
					}
				}
				if (p.flags & FieldFlag_by_ptr) != 0 {
					if is_type_internally_pointer_like(type) {
						error(
							name,
							"'#by_ptr' can only be applied to non-pointer-like parameters",
						)
						p.flags &~= FieldFlag_by_ptr // Remove the flag
					}
				}
				if (p.flags & FieldFlag_no_capture) != 0 {
					if is_variadic && variadic_index == len(variables) {
						if (p.flags & FieldFlag_c_vararg) != 0 {
							error(
								name,
								"'#no_capture' cannot be applied to a #c_vararg parameter",
							)
							p.flags &~= FieldFlag_no_capture
						} else {
							error(
								name,
								"'#no_capture' is already implied on all variadic parameter",
							)
						}
					} else if is_type_polymorphic(type) {
						// ignore
					} else {
						if is_type_internally_pointer_like(type) {
							error(name, "'#no_capture' is currently reserved for future use")
						} else {
							begin_error_block()
							defer end_error_block()
							error(
								name,
								"'#no_capture' can only be applied to pointer-like types",
							)
							error_line(
								"\t'#no_capture' does not currently do anything useful\n",
							)
							p.flags &~= FieldFlag_no_capture
						}
					}
				}

				if is_poly_name {
					if (p.flags & FieldFlag_no_alias) != 0 {
						error(
							name,
							"'#no_alias' can only be applied to non constant values",
						)
						p.flags &~= FieldFlag_no_alias // Remove the flag
					}
					if (p.flags & FieldFlag_any_int) != 0 {
						error(name, "'#any_int' can only be applied to variable fields")
						p.flags &~= FieldFlag_any_int
					}
					if (p.flags & FieldFlag_const) != 0 {
						error(name, "'#const' can only be applied to variable fields")
						p.flags &~= FieldFlag_const
					}
					if (p.flags & FieldFlag_by_ptr) != 0 {
						error(name, "'#by_ptr' can only be applied to variable fields")
						p.flags &~= FieldFlag_by_ptr
					}
					if (p.flags & FieldFlag_no_capture) != 0 {
						error(name, "'#no_capture' can only be applied to variable fields")
						p.flags &~= FieldFlag_no_capture
					}

					if !is_type_polymorphic(type) &&
					   check_constant_parameter_value(type, params[i]) {
						// failed
					}

					// param = alloc_entity_const_param(scope, name->Ident.token, type, poly_const, is_type_polymorphic(type));

					param = &entities_to_use[entities_to_use_index]
					entities_to_use_index += 1
					INTERNAL_ENTITY_INIT(
						param,
						Entity_Constant,
						scope,
						name.Ident.token,
						type,
					)

					sync.atomic_or(&param.flags, EntityFlag_Used | EntityFlag_Param)
					if is_type_polymorphic(type) {
						sync.atomic_or(&param.flags, EntityFlag_PolyConst)
					}
					param.Constant.value = poly_const

					sync.atomic_store(
						&param.interned_name.value,
						name.Ident.interned.value,
					)
					sync.atomic_store(&param.interned_name_hash, name.Ident.hash)

					param.Constant.field_group_index = field_group_index
				} else {
					// param = alloc_entity_param(scope, name->Ident.token, type, is_using, true);

					param = &entities_to_use[entities_to_use_index]
					entities_to_use_index += 1
					INTERNAL_ENTITY_INIT(
						param,
						Entity_Variable,
						scope,
						name.Ident.token,
						type,
					)

					sync.atomic_store(&param.state, EntityState_Resolved)
					sync.atomic_or(
						&param.flags,
						EntityFlag_Used | EntityFlag_Param | EntityFlag_Value,
					)
					if is_using {
						sync.atomic_or(&param.flags, EntityFlag_Using)
					}

					sync.atomic_store(
						&param.interned_name.value,
						name.Ident.interned.value,
					)
					sync.atomic_store(&param.interned_name_hash, name.Ident.hash)

					param.Variable.param_value = param_value
					param.Variable.field_group_index = field_group_index
					param.Variable.type_expr = type_expr
				}
			}

			if is_variadic && variadic_index == len(variables) {
				sync.atomic_or(&param.flags, EntityFlag_Ellipsis)
				if is_c_vararg {
					sync.atomic_or(&param.flags, EntityFlag_CVarArg)
				} else {
					sync.atomic_or(&param.flags, EntityFlag_NoCapture)
				}
			}

			if (p.flags & FieldFlag_no_alias) != 0 {
				sync.atomic_or(&param.flags, EntityFlag_NoAlias)
			}
			if (p.flags & FieldFlag_no_broadcast) != 0 {
				sync.atomic_or(&param.flags, EntityFlag_NoBroadcast)
			}

			if (p.flags & FieldFlag_any_int) != 0 {
				if !is_type_integer(param.type) && !is_type_enum(param.type) {
					str := type_to_string(param.type)
					error(
						name,
						"A parameter with '#any_int' must be an integer, got %s",
						strings.to_string(str),
					)
					gb_string_free(str)
				}
				sync.atomic_or(&param.flags, EntityFlag_AnyInt)
			}
			if (p.flags & FieldFlag_const) != 0 {
				sync.atomic_or(&param.flags, EntityFlag_ConstInput)
			}
			if (p.flags & FieldFlag_by_ptr) != 0 {
				sync.atomic_or(&param.flags, EntityFlag_ByPtr)
			}
			if (p.flags & FieldFlag_no_capture) != 0 {
				sync.atomic_or(&param.flags, EntityFlag_NoCapture)
			}

			sync.atomic_store(&param.state, EntityState_Resolved) // NOTE(bill): This should have be resolved whilst determining it
			add_entity(ctx, scope, name, param)
			if is_using {
				add_entity_use(ctx, name, param)
			}
			append(&variables, param)
		}
	}

	if is_variadic {
		assert(variadic_index >= 0)
		assert(len(params) > 0)
	}

	specialization_count := 0
	if scope != nil {
		it := scope_map_begin(&scope.elements)
		end := scope_map_end(&scope.elements)
		for !ScopeMapIterator_operator_equal(&it, end) {
			entry := ScopeMapIterator_operator_cast(&it)
			e := entry[0].value
			if e.kind == Entity_TypeName {
				t := e.type
				if t.kind == Type_Generic && t.Generic.specialized != nil {
					specialization_count += 1
				}
			}
			ScopeMapIterator_operator_increment(&it)
		}
	}

	tuple := alloc_type_tuple()
	tuple.Tuple.variables = variables[:]

	if success_ != nil {success_^ = success}
	if specialization_count_ !=
	   nil {specialization_count_^ = specialization_count}
	if is_variadic_ != nil {is_variadic_^ = is_variadic}
	if variadic_index_ != nil {variadic_index_^ = variadic_index}

	return tuple

	INTERNAL_ENTITY_INIT :: proc(
		e_: ^Entity,
		kind_: EntityKind,
		scope_: ^Scope,
		token_: Token,
		type_: ^Type,
	) {
		e_.kind = kind_
		sync.atomic_store(&e_.state, EntityState_Unresolved)
		e_.scope = scope_
		e_.token = token_
		e_.type = type_
		e_.id = next_entity_id()
		if token_.pos.file_id != 0 {
			e_.file = thread_unsafe_get_ast_file_from_id(token_.pos.file_id)
		}
	}
}
// Check if an AST node references any polymorphic type parameters
// TODO(bill): is this even complete enough?
ast_references_poly_params :: proc(scope: ^Scope, node: ^Ast) -> bool {
	if node == nil {return false}
	#partial switch node.kind {
	case Ast_Ident:
		e := scope_lookup(scope, node.Ident.interned, node.Ident.hash)
		if e != nil &&
		   e.kind == Entity_TypeName &&
		   e.type != nil &&
		   e.type.kind == Type_Generic {return true}
		return false
	case Ast_SelectorExpr:
		return ast_references_poly_params(scope, node.SelectorExpr.expr)
	case Ast_IndexExpr:
		return ast_references_poly_params(scope, node.IndexExpr.expr)
	case Ast_CallExpr:
		for arg in node.CallExpr.args {
			if ast_references_poly_params(scope, arg) {return true}
		}
		return ast_references_poly_params(scope, node.CallExpr.proc_)
	case Ast_CompoundLit:
		return ast_references_poly_params(scope, node.CompoundLit.type)
	case Ast_UnaryExpr:
		return ast_references_poly_params(scope, node.UnaryExpr.expr)
	case Ast_BinaryExpr:
		return(
			ast_references_poly_params(scope, node.BinaryExpr.left) ||
			ast_references_poly_params(scope, node.BinaryExpr.right) \
		)
	case Ast_TernaryIfExpr:
		return(
			ast_references_poly_params(scope, node.TernaryIfExpr.x) ||
			ast_references_poly_params(scope, node.TernaryIfExpr.cond) ||
			ast_references_poly_params(scope, node.TernaryIfExpr.y) \
		)
	case Ast_TernaryWhenExpr:
		return(
			ast_references_poly_params(scope, node.TernaryWhenExpr.x) ||
			ast_references_poly_params(scope, node.TernaryWhenExpr.cond) ||
			ast_references_poly_params(scope, node.TernaryWhenExpr.y) \
		)
	case Ast_ParenExpr:
		return ast_references_poly_params(scope, node.ParenExpr.expr)
	case Ast_DerefExpr:
		return ast_references_poly_params(scope, node.DerefExpr.expr)
	case Ast_PointerType:
		return ast_references_poly_params(scope, node.PointerType.type)
	case Ast_ArrayType:
		return(
			ast_references_poly_params(scope, node.ArrayType.elem) ||
			ast_references_poly_params(scope, node.ArrayType.count) \
		)
	case Ast_FixedCapacityDynamicArrayType:
		return(
			ast_references_poly_params(
				scope,
				node.FixedCapacityDynamicArrayType.elem,
			) ||
			ast_references_poly_params(
				scope,
				node.FixedCapacityDynamicArrayType.capacity,
			) \
		)
	case Ast_DynamicArrayType:
		return ast_references_poly_params(scope, node.DynamicArrayType.elem)
	case Ast_MapType:
		return(
			ast_references_poly_params(scope, node.MapType.key) ||
			ast_references_poly_params(scope, node.MapType.value) \
		)
	}
	return false
}
check_get_results :: proc(
	ctx: ^CheckerContext,
	scope: ^Scope,
	_results: ^Ast,
	operands: ^[dynamic]Operand,
	params_are_polymorphic: bool,
) -> ^Type {
	if _results == nil {return nil}
	assert(_results.kind == Ast_FieldList)
	field_list := &_results.FieldList
	results := field_list.list
	if len(results) == 0 {return nil}
	tuple := alloc_type_tuple()

	variable_count := 0
	for field in results {
		if ast_node_expect(field, Ast_Field) {
			f := &field.Field
			variable_count += max(len(f.names), 1)
		}
	}
	entities_to_use := permanent_alloc_array(Entity, variable_count)
	entities_to_use_index := 0
	variables := make([dynamic]^Entity, 0, variable_count, permanent_allocator())
	field_group_index: i32 = -1
	for i in 0 ..< len(results) {
		field_group_index += 1
		assert(results[i].kind == Ast_Field)
		field := &results[i].Field
		default_value := unparen_expr(field.default_value)
		if operands != nil &&
		   default_value != nil {default_value = clone_ast(default_value)}
		param_value: ParameterValue
		type: ^Type
		if field.type == nil {
			param_value = handle_parameter_value(
				ctx,
				nil,
				&type,
				default_value,
				false,
				operands == nil && params_are_polymorphic,
			)
		} else {
			if ctx.allow_polymorphic_types &&
			   ast_references_poly_params(ctx.scope, field.type) {
				name := expr_to_string_exact(field.type)
				type = alloc_type_generic(
					ctx.scope,
					0,
					string_interner_insert(strings.to_string(name)),
					nil,
				)
				gb_string_free(name)
			} else {
				type = check_type(ctx, field.type)
			}
			if default_value != nil {
				param_value = handle_parameter_value(
					ctx,
					type,
					nil,
					default_value,
					false,
				)
			}
		}
		if type == nil {
			error(results[i], "Invalid parameter type")
			type = t_invalid
		}
		if is_type_untyped(type) {
			error(results[i], "Cannot determine parameter type from a nil")
			type = t_invalid
		}
		if len(field.names) == 0 {
			token := ast_token(field.type)
			token.string = ""
			// Entity *param = alloc_entity_param(scope, token, type, false, false);
			param := &entities_to_use[entities_to_use_index]
			entities_to_use_index += 1
			param.kind = Entity_Variable
			sync.atomic_store(&param.state, EntityState_Unresolved)
			param.scope = scope
			param.token = token
			param.type = type
			param.id = next_entity_id()
			if token.pos.file_id !=
			   0 {param.file = thread_unsafe_get_ast_file_from_id(token.pos.file_id)}
			sync.atomic_store(&param.state, EntityState_Resolved)
			sync.atomic_or(
				&param.flags,
				EntityFlag_Used | EntityFlag_Param | EntityFlag_Result,
			)
			param.Variable.param_value = param_value
			param.Variable.field_group_index = -1
			append(&variables, param)
		} else {
			for j in 0 ..< len(field.names) {
				token := ast_token(results[i])
				if field.type != nil {token = ast_token(field.type)}
				token.string = ""
				name := field.names[j]
				if name.kind != Ast_Ident {
					error(name, "Expected an identifer for as the field name")
				} else {
					token = name.Ident.token
				}
				if is_blank_ident(
					token,
				) {error(name, "Result value cannot be a blank identifer `_`")}
				// Entity *param = alloc_entity_param(scope, token, type, false, false);
				param := &entities_to_use[entities_to_use_index]
				entities_to_use_index += 1
				param.kind = Entity_Variable
				sync.atomic_store(&param.state, EntityState_Unresolved)
				param.scope = scope
				param.token = token
				param.type = type
				param.id = next_entity_id()
				if token.pos.file_id !=
				   0 {param.file = thread_unsafe_get_ast_file_from_id(token.pos.file_id)}
				sync.atomic_store(&param.state, EntityState_Resolved)
				sync.atomic_or(
					&param.flags,
					EntityFlag_Used | EntityFlag_Param | EntityFlag_Result,
				)
				if name.kind == Ast_Ident {
					sync.atomic_store(
						&param.interned_name.value,
						name.Ident.interned.value,
					)
					sync.atomic_store(&param.interned_name_hash, name.Ident.hash)
				}
				param.Variable.param_value = param_value
				param.Variable.field_group_index = field_group_index
				append(&variables, param)
				add_entity(ctx, scope, name, param)
				// NOTE(bill): Removes `declared but not used` when using -vet
				add_entity_use(ctx, name, param)
			}
		}
	}
	for i in 0 ..< len(variables) {
		x := variables[i].token.string
		if len(x) == 0 || is_blank_ident(x) {continue}
		for j := i + 1; j < len(variables); j += 1 {
			y := variables[j].token.string
			if len(y) == 0 || is_blank_ident(y) {continue}
			if x ==
			   y {error(variables[j].token, "Duplicate return value name '%s'", y)}
		}
	}
	tuple.Tuple.variables = variables[:]
	return tuple
}
check_procedure_param_polymorphic_type :: proc(
	ctx: ^CheckerContext,
	type: ^Type,
	type_expr: ^Ast,
) {
	if type == nil ||
	   type_expr == nil ||
	   ctx.in_polymorphic_specialization {return}
	if !is_type_polymorphic_record_unspecialized(type) {return}
	invalid_polymorpic_type_use := false
	#partial switch type_expr.kind {
	case Ast_Ident:
		invalid_polymorpic_type_use = true
	case Ast_SelectorExpr:
		invalid_polymorpic_type_use = true
	}
	if invalid_polymorpic_type_use {
		expr_str := expr_to_string(type_expr)
		defer gb_string_free(expr_str)
		error(
			type_expr,
			"Invalid use of a non-specialized polymorphic type '%s'",
			strings.to_string(expr_str),
		)
	}
}
// NOTE(bill): 'operands' is for generating non generic procedure type
check_procedure_type :: proc(
	ctx: ^CheckerContext,
	type: ^Type,
	proc_type_node: ^Ast,
	operands: ^[dynamic]Operand,
) -> bool {
	assert(proc_type_node.kind == Ast_ProcType)
	pt := &proc_type_node.ProcType
	if ctx.polymorphic_scope == nil &&
	   ctx.allow_polymorphic_types {ctx.polymorphic_scope = ctx.scope}
	c_ := ctx^
	c := &c_
	c.curr_proc_sig = type
	c.in_proc_sig = true
	cc := pt.calling_convention
	if cc == ProcCC_ForeignBlockDefault {
		cc = ProcCC_CDecl
		if int(c.foreign_context.default_cc) >
		   0 {cc = c.foreign_context.default_cc}
	}
	assert(int(cc) > 0)
	if cc ==
	   ProcCC_Odin {sync.atomic_or(&c.scope.flags, ScopeFlag_ContextDefined)} else {sync.atomic_and(&c.scope.flags, ~u32(ScopeFlag_ContextDefined))}
	arch := build_context.metrics.arch
	#partial switch cc {
	case ProcCC_StdCall, ProcCC_FastCall, ProcCC_VectorCall:
		if arch != TargetArch_i386 && arch != TargetArch_amd64 {
			error(
				proc_type_node,
				"Invalid procedure calling convention \"%s\" for target architecture, expected either i386 or amd64, got %s",
				proc_calling_convention_strings[cc],
				target_arch_names[arch],
			)
		}
	case ProcCC_Win64, ProcCC_SysV:
		if arch != TargetArch_amd64 {
			error(
				proc_type_node,
				"Invalid procedure calling convention \"%s\" for target architecture, expected amd64, got %s",
				proc_calling_convention_strings[cc],
				target_arch_names[arch],
			)
		}
	}
	variadic := false
	variadic_index := -1
	success := true
	specialization_count := 0
	params := check_get_params(
		c,
		c.scope,
		pt.params,
		&variadic,
		&variadic_index,
		&success,
		&specialization_count,
		operands,
	)
	no_poly_return := c.disallow_polymorphic_return_types
	c.disallow_polymorphic_return_types = c.scope == c.polymorphic_scope
	// NOTE(zen3ger): if the parapoly scope is the current proc's scope, then the return types shall not declare new poly vars
	params_are_polymorphic :=
		params != nil && are_params_polymorphic(params.Tuple.variables)
	results := check_get_results(
		c,
		c.scope,
		pt.results,
		operands,
		params_are_polymorphic,
	)
	c.disallow_polymorphic_return_types = no_poly_return
	param_count := 0
	result_count := 0
	if params != nil {param_count = len(params.Tuple.variables)}
	if results != nil {result_count = len(results.Tuple.variables)}
	if result_count > 0 {
		first := results.Tuple.variables[0]
		type.Proc.has_named_results = first.token.string != ""
	}
	optional_ok := (pt.tags & ProcTag_optional_ok) != 0
	if optional_ok {
		if result_count != 2 {
			error(
				proc_type_node,
				"A procedure type with the #optional_ok tag requires 2 return values, got %d",
				result_count,
			)
		} else {
			second := results.Tuple.variables[1]
			if is_type_polymorphic(second.type) {
				// ignore
			} else if is_type_boolean(second.type) {
				// GOOD
			} else {
				error(
					second.token,
					"Second return value of an #optional_ok procedure must be a boolean, got %s",
					strings.to_string(type_to_string(second.type)),
				)
			}
		}
	}
	if (pt.tags & ProcTag_optional_allocator_error) != 0 {
		if optional_ok {error(proc_type_node, "A procedure type cannot have both an #optional_ok tag and #optional_allocator_error")}
		optional_ok = true
		if result_count != 2 {
			error(
				proc_type_node,
				"A procedure type with the #optional_allocator_error tag requires 2 return values, got %d",
				result_count,
			)
		} else {
			init_mem_allocator(c.checker)
			type := results.Tuple.variables[1].type
			if !are_types_identical(type, t_allocator_error) {
				t := type_to_string(type)
				error(
					proc_type_node,
					"A procedure type with the #optional_allocator_error expects a `runtime.Allocator_Error`, got '%s'",
					strings.to_string(t),
				)
				gb_string_free(t)
			}
		}
	}
	type.Proc.node = proc_type_node
	type.Proc.scope = c.scope
	type.Proc.params = params
	type.Proc.param_count = i32(param_count)
	type.Proc.results = results
	type.Proc.result_count = i32(result_count)
	type.Proc.variadic = variadic
	type.Proc.variadic_index = i32(variadic_index)
	type.Proc.calling_convention = cc
	type.Proc.is_polymorphic = pt.generic
	type.Proc.specialization_count = specialization_count
	type.Proc.diverging = pt.diverging
	type.Proc.optional_ok = optional_ok
	is_polymorphic := false
	for i in 0 ..< param_count {
		e := params.Tuple.variables[i]
		if e.kind != Entity_Variable {
			is_polymorphic = true
		} else if is_type_polymorphic(e.type) {
			check_procedure_param_polymorphic_type(c, e.type, e.Variable.type_expr)
			is_polymorphic = true
		}
		if (sync.atomic_load(&e.flags) & EntityFlag_CVarArg) != 0 {
			if i != param_count - 1 {
				error(e.token, "#c_vararg can only be applied to the last parameter")
				continue
			}
			#partial switch cc {
			case:
				type.Proc.c_vararg = true
			case ProcCC_Odin, ProcCC_Contextless, ProcCC_VectorCall:
				error(e.token, "Calling convention does not support #c_vararg")
			}
		}
	}
	for i in 0 ..< result_count {
		e := results.Tuple.variables[i]
		if e.kind != Entity_Variable {
			is_polymorphic = true
			break
		} else if is_type_polymorphic(e.type) {
			is_polymorphic = true
			break
		}
	}
	type.Proc.is_polymorphic = is_polymorphic
	return success
}
check_array_count :: proc(ctx: ^CheckerContext, o: ^Operand, e: ^Ast) -> i64 {
	if e == nil {return 0}
	if e.kind == Ast_UnaryExpr {
		op := e.UnaryExpr.op
		if op.kind == Token_Question {return -1}
		if e.UnaryExpr.expr == nil {
			error(op, "Invalid array count '[%s]'", op.string)
			return 0
		}
	}

	check_expr_or_type(ctx, o, e, nil)
	if o.mode == Addressing_Type {
		ot := base_type(o.type)
		if ot.kind == Type_Generic {
			if ctx.allow_polymorphic_types {
				if ot.Generic.specialized != nil {
					ot.Generic.specialized = nil
					error(
						o.expr,
						"Polymorphic array length cannot have a specialization",
					)
				}
				return 0
			}
		}
		if is_type_enum(ot) {return -1}
	}

	if o.mode != Addressing_Constant {
		if o.mode != Addressing_Invalid {
			entity := entity_of_node(o.expr)
			is_poly_type := false
			if entity != nil {
				is_poly_type =
					entity.kind == Entity_TypeName &&
					entity.type == t_typeid &&
					(sync.atomic_load(&entity.flags) & EntityFlag_PolyConst) != 0
			}

			// NOTE(bill, 2021-03-27): Improve error message for parametric polymorphic parameters which want to generate
			// and enumerated array but cannot determine what it ought to be yet
			if ctx.allow_polymorphic_types && is_poly_type {return 0}

			begin_error_block()
			defer end_error_block()
			s := expr_to_string(o.expr)
			error(
				e,
				"Array count must be a constant integer, got %s",
				strings.to_string(s),
			)
			gb_string_free(s)
			if is_poly_type {
				error_line(
					"\tSuggestion: 'where' clause may be required to restrict the enumerated array index type to an enum\n",
				)
				error_line(
					"\t            'where intrinsics.type_is_enum(%s)'\n",
					entity.token.string,
				)
			}
			o.mode = Addressing_Invalid
			o.type = t_invalid
		}
		return 0
	}
	type := core_type(o.type)
	if is_type_untyped(type) || is_type_integer(type) {
		value := o.value
		if value.kind == ExactValue_Float || value.kind == ExactValue_Rational {
			// NOTE: an integral float is a valid count, but it must be range checked as an integer
			value = exact_value_to_integer(value)
		}
		if value.kind == ExactValue_Integer {
			count := value.value_integer
			if big_int_is_neg(&count) {
				a := heap_allocator()
				str := big_int_to_string(a, &count)
				error(e, "Invalid negative array count, %s", str)
				delete(str, a)
				return 0
			}
			bits := mp_count_bits(&count)
			if bits == 0 {return 0}
			if bits <= 60 {return i64(big_int_to_u64(&count))}
			a := heap_allocator()
			str := big_int_to_string(a, &count)
			error(e, "Array count too large, %s", str)
			delete(str, a)
			return 0
		}
	}
	error(e, "Array count must be a constant integer")
	return 0
}
make_optional_ok_type :: proc(value: ^Type, typed: bool) -> ^Type {
	a := permanent_allocator()
	t := alloc_type_tuple()
	t.Tuple.variables = make([]^Entity, 2, a)
	t.Tuple.variables[0] = alloc_entity_field(nil, blank_token, value, false, 0)
	t.Tuple.variables[1] = alloc_entity_field(
		nil,
		blank_token,
		typed ? t_bool : t_untyped_bool,
		false,
		1,
	)
	return t
}
map_cell_size_and_len :: proc(type: ^Type, size_: ^i64, len_: ^i64) {
	elem_sz := type_size_of(type)
	len: i64 = 1
	if 0 < elem_sz && elem_sz < MAP_CELL_CACHE_LINE_SIZE {
		len = MAP_CELL_CACHE_LINE_SIZE / elem_sz
	}
	size := align_formula(elem_sz * len, MAP_CELL_CACHE_LINE_SIZE)
	if size_ != nil {size_^ = size}
	if len_ != nil {len_^ = len}
}
get_map_cell_type :: proc(type: ^Type) -> ^Type {
	size, len: i64
	elem_size := type_size_of(type)
	map_cell_size_and_len(type, &size, &len)
	if size == len * elem_size {return type}
	padding := size - len * elem_size
	assert(padding > 0)
	// Padding exists
	s := alloc_type_struct()
	scope := create_scope(nil, nil)
	s.Struct.fields = make([]^Entity, 2, permanent_allocator())
	s.Struct.fields[0] = alloc_entity_field(
		scope,
		make_token_ident("v"),
		alloc_type_array(type, len),
		false,
		0,
		EntityState_Resolved,
	)
	s.Struct.fields[1] = alloc_entity_field(
		scope,
		make_token_ident("_"),
		alloc_type_array(t_u8, padding),
		false,
		1,
		EntityState_Resolved,
	)
	s.Struct.scope = scope
	wait_signal_set(&s.Struct.fields_wait_signal)
	_ = type_size_of(s)
	return s
}
init_map_internal_debug_types :: proc(type: ^Type) {
	assert(type.kind == Type_Map)
	assert(t_allocator != nil)
	if type.Map.debug_metadata_type != nil {return}
	key := type.Map.key
	value := type.Map.value
	assert(key != nil)
	assert(value != nil)
	key_cell := get_map_cell_type(key)
	value_cell := get_map_cell_type(value)
	metadata_type := alloc_type_struct()
	metadata_scope := create_scope(nil, nil)
	metadata_type.Struct.fields = make([]^Entity, 5, permanent_allocator())
	metadata_type.Struct.fields[0] = alloc_entity_field(
		metadata_scope,
		make_token_ident("key"),
		key,
		false,
		0,
		EntityState_Resolved,
	)
	metadata_type.Struct.fields[1] = alloc_entity_field(
		metadata_scope,
		make_token_ident("value"),
		value,
		false,
		1,
		EntityState_Resolved,
	)
	metadata_type.Struct.fields[2] = alloc_entity_field(
		metadata_scope,
		make_token_ident("hash"),
		t_uintptr,
		false,
		2,
		EntityState_Resolved,
	)
	metadata_type.Struct.fields[3] = alloc_entity_field(
		metadata_scope,
		make_token_ident("key_cell"),
		key_cell,
		false,
		3,
		EntityState_Resolved,
	)
	metadata_type.Struct.fields[4] = alloc_entity_field(
		metadata_scope,
		make_token_ident("value_cell"),
		value_cell,
		false,
		4,
		EntityState_Resolved,
	)
	metadata_type.Struct.scope = metadata_scope
	metadata_type.Struct.node = nil
	wait_signal_set(&metadata_type.Struct.fields_wait_signal)
	_ = type_size_of(metadata_type)
	// NOTE(bill): ^struct{key: Key, value: Value, hash: uintptr}
	metadata_type = alloc_type_pointer(metadata_type)
	scope := create_scope(nil, nil)
	debug_type := alloc_type_struct()
	debug_type.Struct.fields = make([]^Entity, 3, permanent_allocator())
	debug_type.Struct.fields[0] = alloc_entity_field(
		scope,
		make_token_ident("data"),
		metadata_type,
		false,
		0,
		EntityState_Resolved,
	)
	debug_type.Struct.fields[1] = alloc_entity_field(
		scope,
		make_token_ident("len"),
		t_int,
		false,
		1,
		EntityState_Resolved,
	)
	debug_type.Struct.fields[2] = alloc_entity_field(
		scope,
		make_token_ident("allocator"),
		t_allocator,
		false,
		2,
		EntityState_Resolved,
	)
	debug_type.Struct.scope = scope
	debug_type.Struct.node = nil
	wait_signal_set(&debug_type.Struct.fields_wait_signal)
	_ = type_size_of(debug_type)
	type.Map.debug_metadata_type = debug_type
}
init_map_internal_types :: proc(type: ^Type) {
	assert(type.kind == Type_Map)
	assert(t_allocator != nil)
	if type.Map.lookup_result_type != nil {return}
	key := type.Map.key
	value := type.Map.value
	assert(key != nil)
	assert(value != nil)
	type.Map.lookup_result_type = make_optional_ok_type(value, true)
}
add_map_key_type_dependencies :: proc(ctx: ^CheckerContext, key: ^Type) {
	key := key
	if build_context.bedrock {
		// the map runtime is declared '#+build !bedrock'
		return
	}
	key = core_type(key)
	if is_type_cstring(key) {
		add_package_dependency(ctx, "runtime", "default_hasher_cstring")
	} else if is_type_cstring16(key) {
		add_package_dependency(ctx, "runtime", "default_hasher_cstring16")
	} else if is_type_string16(key) {
		add_package_dependency(ctx, "runtime", "default_hasher_string16")
	} else if is_type_string(key) {
		add_package_dependency(ctx, "runtime", "default_hasher_string")
	} else if !is_type_polymorphic(key) {
		if !is_type_comparable(key) {return}
		if is_type_simple_compare(key) {
			add_package_dependency(
				ctx,
				"runtime",
				runtime_default_hasher_fixed_name(&ctx.checker.info),
			)
			return
		}
		if key.kind == Type_Basic {
			if (key.Basic.flags & BasicFlag_Quaternion) != 0 {
				add_package_dependency(ctx, "runtime", "default_hasher_f64")
				add_package_dependency(ctx, "runtime", "default_hasher_quaternion256")
				return
			} else if (key.Basic.flags & BasicFlag_Complex) != 0 {
				add_package_dependency(ctx, "runtime", "default_hasher_f64")
				add_package_dependency(ctx, "runtime", "default_hasher_complex128")
				return
			} else if (key.Basic.flags & BasicFlag_Float) != 0 {
				add_package_dependency(ctx, "runtime", "default_hasher_f64")
				return
			}
		}
		if key.kind == Type_Struct {
			add_package_dependency(ctx, "runtime", "default_hasher")
			for field in key.Struct.fields {
				add_map_key_type_dependencies(ctx, field.type)
			}
		} else if key.kind == Type_Union {
			add_package_dependency(ctx, "runtime", "default_hasher")
			for v in key.Union.variants {
				add_map_key_type_dependencies(ctx, v)
			}
		} else if key.kind == Type_EnumeratedArray {
			add_package_dependency(ctx, "runtime", "default_hasher")
			add_map_key_type_dependencies(ctx, key.EnumeratedArray.elem)
		} else if key.kind == Type_Array {
			add_package_dependency(ctx, "runtime", "default_hasher")
			add_map_key_type_dependencies(ctx, key.Array.elem)
		} else if key.kind == Type_Matrix {
			add_package_dependency(ctx, "runtime", "default_hasher")
			add_map_key_type_dependencies(ctx, key.Matrix.elem)
		} else if key.kind == Type_SimdVector {
			add_package_dependency(ctx, "runtime", "default_hasher")
			add_map_key_type_dependencies(ctx, key.SimdVector.elem)
		}
	}
}
check_map_type :: proc(ctx: ^CheckerContext, type: ^Type, node: ^Ast) {
	assert(type.kind == Type_Map)
	fmt.assertf(
		node.kind == Ast_MapType,
		"expected '%s' got '%s'",
		ast_strings[Ast_MapType],
		ast_strings[node.kind],
	)
	mt := &node.MapType
	if mt.key == nil {
		if mt.value != nil {
			value := check_type(ctx, mt.value)
			str := type_to_string(value)
			error(
				node,
				"Missing map key type, got 'map[]%s'",
				strings.to_string(str),
			)
			gb_string_free(str)
			return
		}
		error(node, "Missing map key type, got 'map[]T'")
		return
	}
	key := check_type(ctx, mt.key)
	value := check_type(ctx, mt.value)
	if !is_type_valid_for_keys(key) {
		if is_type_boolean(key) {
			error(
				node,
				"A boolean cannot be used as a key for a map, use an array instead for this case",
			)
		} else {
			str := type_to_string(key)
			error(
				node,
				"Invalid type of a key for a map, got '%s'",
				strings.to_string(str),
			)
			gb_string_free(str)
		}
	}
	if type_size_of(key) == 0 {
		str := type_to_string(key)
		error(
			node,
			"Invalid type of a key for a map of size 0, got '%s'",
			strings.to_string(str),
		)
		gb_string_free(str)
	}
	type.Map.key = key
	type.Map.value = value
	add_map_key_type_dependencies(ctx, key)
	add_comparison_procedures_for_fields(ctx, key)
	init_core_map_type(ctx.checker)
	init_map_internal_types(type)
	if build_context.bedrock {
		error(node, "'map' is not a valid type when using '-bedrock'")
	}
}
check_matrix_type :: proc(ctx: ^CheckerContext, type: ^^Type, node: ^Ast) {
	assert(node.kind == .Ast_MatrixType)
	mt := &node.MatrixType
	row, column: Operand
	row_count := check_array_count(ctx, &row, mt.row_count)
	column_count := check_array_count(ctx, &column, mt.column_count)
	generic_row, generic_column: ^Type
	if row.mode == .Addressing_Type &&
	   row.type.kind == .Type_Generic {generic_row = row.type}
	if column.mode == .Addressing_Type &&
	   column.type.kind == .Type_Generic {generic_column = column.type}
	if generic_row == nil && row_count < MATRIX_ELEMENT_COUNT_MIN {
		if row.expr == nil {
			error(node, "Invalid matrix row count, got nothing")
		} else {
			s := expr_to_string(row.expr)
			error(
				row.expr,
				"Invalid matrix row count, expected %d+ rows, got %s",
				MATRIX_ELEMENT_COUNT_MIN,
				strings.to_string(s),
			)
			gb_string_free(s)
		}
	}
	if generic_column == nil && column_count < MATRIX_ELEMENT_COUNT_MIN {
		if column.expr == nil {
			error(node, "Invalid matrix column count, got nothing")
		} else {
			s := expr_to_string(column.expr)
			error(
				column.expr,
				"Invalid matrix column count, expected %d+ columns, got %s",
				MATRIX_ELEMENT_COUNT_MIN,
				strings.to_string(s),
			)
			gb_string_free(s)
		}
	}
	if generic_row == nil && generic_column == nil {
		// row_count*column_count can overflow and wrap back under the limit, so test the
		// dimensions first; each is at least MATRIX_ELEMENT_COUNT_MIN. Either one exceeding
		// the maximum means the product does too
		if row_count > MATRIX_ELEMENT_COUNT_MAX ||
		   column_count > MATRIX_ELEMENT_COUNT_MAX ||
		   row_count * column_count > MATRIX_ELEMENT_COUNT_MAX {
			// the element count is only printable when the multiply cannot overflow, which is
			// exactly the case the dimension test above catches
			if row_count != 0 && column_count > max(i64) / row_count {
				error(
					node,
					"Matrix types are limited to a maximum of %d elements, got %d by %d",
					MATRIX_ELEMENT_COUNT_MAX,
					row_count,
					column_count,
				)
			} else {
				error(
					node,
					"Matrix types are limited to a maximum of %d elements, got %d by %d (%d elements)",
					MATRIX_ELEMENT_COUNT_MAX,
					row_count,
					column_count,
					row_count * column_count,
				)
			}
		}
	}
	elem := check_type_expr(ctx, mt.elem, nil)
	// A `$T: typeid` param referenced by ident (e.g. proc($T: typeid) -> matrix[2,2]T) resolves to
	// t_typeid; represent it as its Type_Generic so the element is properly polymorphic.
	if elem == t_typeid {
		e := entity_of_node(mt.elem)
		if e != nil && e.kind == .Entity_TypeName && e.TypeName.is_type_alias {
			gen := alloc_type_generic(ctx.scope, 0, entity_interned_name(e), nil)
			gen.Generic.entity = e
			elem = gen
		}
	}
	if !is_type_valid_for_matrix_elems(elem) {
		s := type_to_string(elem)
		error(
			column.expr,
			"Matrix elements types are limited to integers, floats, and complex, got %s",
			strings.to_string(s),
		)
		gb_string_free(s)
	}
	type^ = alloc_type_matrix(
		elem,
		row_count,
		column_count,
		generic_row,
		generic_column,
		mt.is_row_major,
	)
	return
}
complete_soa_type :: proc(
	checker: ^Checker,
	t: ^Type,
	wait_to_finish: bool,
) -> bool {
	original_type := t
	_ = original_type
	t := base_type(t)
	if t == nil || !is_type_soa_struct(t) {return true}
	sync.mutex_lock(&t.Struct.soa_mutex)
	defer sync.mutex_unlock(&t.Struct.soa_mutex)
	if sync.atomic_load(&t.Struct.fields_wait_signal.futex) != 0 {return true}
	field_count: int
	extra_field_count: i32
	#partial switch t.Struct.soa_kind {
	case .StructSoa_Fixed:
		extra_field_count = 0
	case .StructSoa_Slice:
		extra_field_count = 1
	case .StructSoa_Dynamic:
		extra_field_count = 3
	case .StructSoa_FixedCapacityDynamic:
		extra_field_count = 1
	}
	scope := t.Struct.scope
	elem := t.Struct.soa_elem
	assert(base_type(elem).kind == .Type_Struct)
	if wait_to_finish {wait_for_soa_split_types(elem)} else {assert(soa_split_types_complete(elem))}
	add_entity_local :: proc(scope: ^Scope, entity: ^Entity) {
		name := entity.token.string
		if !is_blank_ident(name) {
			ie := scope_insert(scope, entity)
			if ie != nil {redeclaration_error(name, entity, ie)}
		}
	}
	field_count = soa_make_columns(t, scope, int(extra_field_count))
	for i in 0 ..< field_count {
		add_entity_local(scope, t.Struct.fields[i])
		sync.atomic_or(&t.Struct.fields[i].flags, EntityFlag_Used)}
	if t.Struct.soa_kind != .StructSoa_Fixed {
		len_field := alloc_entity_field(
			scope,
			make_token_ident("__$len"),
			t_int,
			false,
			i32(field_count) + 0,
		)
		t.Struct.fields[field_count + 0] = len_field
		add_entity_local(scope, len_field)
		sync.atomic_or(&len_field.flags, EntityFlag_Used)
		if t.Struct.soa_kind == .StructSoa_Dynamic {
			cap_field := alloc_entity_field(
				scope,
				make_token_ident("__$cap"),
				t_int,
				false,
				i32(field_count) + 1,
			)
			t.Struct.fields[field_count + 1] = cap_field
			add_entity_local(scope, cap_field)
			sync.atomic_or(&cap_field.flags, EntityFlag_Used)
			init_mem_allocator(checker)
			allocator_field := alloc_entity_field(
				scope,
				make_token_ident("allocator"),
				t_allocator,
				false,
				i32(field_count) + 2,
			)
			t.Struct.fields[field_count + 2] = allocator_field
			add_entity_local(scope, allocator_field)
			sync.atomic_or(&allocator_field.flags, EntityFlag_Used)}
	}
	// add_type_info_type(ctx, original_type);
	wait_signal_set(&t.Struct.fields_wait_signal)
	return true
}
complete_soa_type_worker :: proc(data: rawptr) -> i32 {
	wd := cast(^SoaTypeWorkerData)data
	complete_soa_type(wd.ctx.checker, wd.type, wd.wait_to_finish)
	return 0
}
add_soa_columns :: proc(
	ctx: ^CheckerContext,
	soa: ^Type,
	scope: ^Scope,
	extra_field_count: int,
) -> int {
	count := soa_make_columns(soa, scope, extra_field_count)
	for i in 0 ..< count {
		add_entity(ctx, scope, nil, soa.Struct.fields[i])
		add_entity_use(ctx, nil, soa.Struct.fields[i])
	}
	return count
}
make_soa_struct_internal :: proc(
	ctx: ^CheckerContext,
	array_typ_expr: ^Ast,
	elem_expr: ^Ast,
	elem: ^Type,
	count: i64,
	generic_type: ^Type,
	soa_kind: StructSoaKind,
) -> ^Type {
	bt_elem := base_type(elem)
	is_polymorphic := is_type_polymorphic(elem)
	if !is_polymorphic &&
	   !is_type_struct(elem) &&
	   !is_type_raw_union(elem) &&
	   !(is_type_array(elem) && bt_elem.Array.count <= 4) {
		str := type_to_string(elem)
		error(
			elem_expr,
			"Invalid type for an #soa array, expected a struct or array of length 4 or below, got '%s'",
			strings.to_string(str),
		)
		gb_string_free(str)
		return alloc_type_array(elem, count, generic_type)
	}
	if is_type_soa_struct(elem) {
		str := type_to_string(elem)
		error(
			elem_expr,
			"Invalid type for an #soa array, the element type cannot be an #soa type, got '%s'",
			strings.to_string(str),
		)
		gb_string_free(str)
		return alloc_type_array(elem, count, generic_type)
	}
	// NOTE(bill): `#soa[$N]T` is polymorphic in its count, even when `T` is not.
	if generic_type != nil {is_polymorphic = true}
	soa_struct: ^Type
	scope: ^Scope
	is_complete := false
	field_count: int
	extra_field_count: i32
	#partial switch soa_kind {
	case .StructSoa_Fixed:
		extra_field_count = 0
	case .StructSoa_Slice:
		extra_field_count = 1
	case .StructSoa_Dynamic:
		extra_field_count = 3
	case .StructSoa_FixedCapacityDynamic:
		extra_field_count = 1
	}
	soa_struct = alloc_type_struct()
	soa_struct.Struct.soa_kind = soa_kind
	soa_struct.Struct.soa_elem = elem
	soa_struct.Struct.soa_generic_count = generic_type
	soa_struct.Struct.is_polymorphic = is_polymorphic
	soa_struct.Struct.node = array_typ_expr
	count := count
	if count > i64(max(i32)) {
		count = i64(max(i32))
		error(
			array_typ_expr,
			"Array count too large for an #soa struct, got %d",
			count,
		)
	}
	soa_struct.Struct.soa_count = i32(count)
	scope = create_scope(ctx.info, ctx.scope)
	soa_struct.Struct.scope = scope
	if elem != nil &&
	   elem.kind ==
		   .Type_Named {add_declaration_dependency(ctx, elem.Named.type_name)}
	if is_polymorphic {
		field_count = 0
		soa_struct.Struct.fields = make(
			[]^Entity,
			field_count + int(extra_field_count),
			permanent_allocator(),
		)
		soa_struct.Struct.tags = raw_data(
			make(
				[]string,
				field_count + int(extra_field_count),
				permanent_allocator(),
			),
		)
		is_complete = true
	} else if soa_split_types_complete(elem) {
		assert(is_type_array(elem) || is_type_struct(elem))
		assert(!soa_has_inline_fields(soa_struct) || count >= 0)
		field_count = add_soa_columns(
			ctx,
			soa_struct,
			scope,
			int(extra_field_count),
		)
		is_complete = true
	}
	if is_complete && soa_kind != .StructSoa_Fixed {
		len_field := alloc_entity_field(
			scope,
			make_token_ident("__$len"),
			t_int,
			false,
			i32(field_count) + 0,
		)
		soa_struct.Struct.fields[field_count + 0] = len_field
		add_entity(ctx, scope, nil, len_field)
		add_entity_use(ctx, nil, len_field)
		if soa_kind == .StructSoa_Dynamic {
			cap_field := alloc_entity_field(
				scope,
				make_token_ident("__$cap"),
				t_int,
				false,
				i32(field_count) + 1,
			)
			soa_struct.Struct.fields[field_count + 1] = cap_field
			add_entity(ctx, scope, nil, cap_field)
			add_entity_use(ctx, nil, cap_field)
			init_mem_allocator(ctx.checker)
			allocator_field := alloc_entity_field(
				scope,
				make_token_ident("allocator"),
				t_allocator,
				false,
				i32(field_count) + 2,
			)
			soa_struct.Struct.fields[field_count + 2] = allocator_field
			add_entity(ctx, scope, nil, allocator_field)
			add_entity_use(ctx, nil, allocator_field)
		}
	}
	token: Token
	token.string = "Base_Type"
	base_type_entity := alloc_entity_type_name(
		scope,
		token,
		elem,
		.EntityState_Resolved,
	)
	add_entity(ctx, scope, nil, base_type_entity)
	if is_complete {
		add_type_info_type(ctx, soa_struct)
		wait_signal_set(&soa_struct.Struct.fields_wait_signal)
	} else if global_group_context.soa_types != nil {
		// NOTE: no task waits on the element type, which could hold every thread of the pool
		append(global_group_context.soa_types, soa_struct)
	} else {
		wd := permanent_alloc_item(SoaTypeWorkerData)
		wd.ctx = ctx^
		wd.type = soa_struct
		wd.wait_to_finish = true
		mpsc_enqueue(&ctx.checker.soa_types_to_complete, soa_struct)
		worker_adapter :: proc(data: rawptr) -> int {
			return int(complete_soa_type_worker(data))
		}
		thread_pool_add_task(worker_adapter, wd)
	}
	return soa_struct
}
make_soa_struct_fixed :: proc(
	ctx: ^CheckerContext,
	array_typ_expr: ^Ast,
	elem_expr: ^Ast,
	elem: ^Type,
	count: i64,
	generic_type: ^Type,
) -> ^Type {
	return make_soa_struct_internal(
		ctx,
		array_typ_expr,
		elem_expr,
		elem,
		count,
		generic_type,
		.StructSoa_Fixed,
	)
}
make_soa_struct_slice :: proc(
	ctx: ^CheckerContext,
	array_typ_expr: ^Ast,
	elem_expr: ^Ast,
	elem: ^Type,
) -> ^Type {
	return make_soa_struct_internal(
		ctx,
		array_typ_expr,
		elem_expr,
		elem,
		-1,
		nil,
		.StructSoa_Slice,
	)
}
make_soa_struct_dynamic_array :: proc(
	ctx: ^CheckerContext,
	array_typ_expr: ^Ast,
	elem_expr: ^Ast,
	elem: ^Type,
) -> ^Type {
	return make_soa_struct_internal(
		ctx,
		array_typ_expr,
		elem_expr,
		elem,
		-1,
		nil,
		.StructSoa_Dynamic,
	)
}
make_soa_struct_fixed_capacity_dynamic_array :: proc(
	ctx: ^CheckerContext,
	array_typ_expr: ^Ast,
	elem_expr: ^Ast,
	elem: ^Type,
	capacity: i64,
	generic_type: ^Type,
) -> ^Type {
	return make_soa_struct_internal(
		ctx,
		array_typ_expr,
		elem_expr,
		elem,
		capacity,
		generic_type,
		.StructSoa_FixedCapacityDynamic,
	)
}
// NOTE(bill): `[N]T(x)` is an array of `T(x)`, not a conversion to `[N]T`, which is written `([N]T)(x)`.
// When `T` is a type that takes no parameters, `T(x)` cannot be a type, so it was meant as that conversion.
check_array_elem_is_conversion :: proc(ctx: ^CheckerContext, e: ^Ast) -> bool {
	assert(e.kind == .Ast_ArrayType)
	at := &e.ArrayType
	if at.elem.kind != .Ast_CallExpr {return false}
	ce := &at.elem.CallExpr
	o: Operand
	check_expr_or_type(ctx, &o, ce.proc_, nil)
	if o.mode != .Addressing_Type ||
	   is_type_polymorphic_record(o.type) {return false}
	whole := expr_to_string(e)
	call := expr_to_string(at.elem)
	proc_ := expr_to_string(ce.proc_)
	defer gb_string_free(proc_)
	defer gb_string_free(call)
	defer gb_string_free(whole)
	whole_str := strings.to_string(whole)
	call_str := strings.to_string(call)
	proc_str := strings.to_string(proc_)
	kind: cstring = "an array"
	if at.count == nil {kind = "a slice"}
	begin_error_block()
	defer end_error_block()
	error(
		at.elem,
		"'%s' is not a type, so '%s' is not %s type",
		call_str,
		whole_str,
		kind,
	)
	if strings.has_suffix(whole_str, call_str) &&
	   strings.has_prefix(call_str, proc_str) {
		array := whole_str[:len(whole_str) - len(call_str)]
		args := call_str[len(proc_str):]
		error_line(
			"\tSuggestion: A conversion to %s type needs parentheses: '(%s%s)%s'\n",
			kind,
			array,
			proc_str,
			args,
		)
	}
	return true
}
check_array_type_internal :: proc(
	ctx: ^CheckerContext,
	e: ^Ast,
	type: ^^Type,
	named_type: ^Type,
) {
	assert(e.kind == .Ast_ArrayType)
	at := &e.ArrayType
	if check_array_elem_is_conversion(ctx, e) {
		type^ = t_invalid
		return
	}
	if at.count != nil {
		o: Operand
		count := check_array_count(ctx, &o, at.count)
		generic_type: ^Type

		elem := check_type_expr(ctx, at.elem, nil)

		if o.mode == .Addressing_Type && o.type.kind == .Type_Generic {
			generic_type = o.type
		} else if o.mode == .Addressing_Type && is_type_enum(o.type) {
			index := o.type
			bt := base_type(index)
			assert(bt.kind == .Type_Enum)

			// the length is `max - min + 1`, computed exactly and then narrowed to an i64. a
			// wide enough enumeration wraps & nothing tests downstream; reject here
			if len(bt.Enum.fields) > 0 &&
			   bt.Enum.min_value != nil &&
			   bt.Enum.max_value != nil {
				span := exact_value_sub(bt.Enum.max_value^, bt.Enum.min_value^)
				len_ := exact_value_add(span, exact_value_i64(1))
				if len_.kind == .ExactValue_Integer &&
				   mp_count_bits(&len_.value_integer) > 60 {
					a := heap_allocator()
					str := big_int_to_string(a, &len_.value_integer)
					error(e, "Enumerated array length too large, %s", str)
					delete(str, a)
					type^ = t_invalid
					return
				}
			}

			t := alloc_type_enumerated_array(
				elem,
				index,
				bt.Enum.min_value,
				bt.Enum.max_value,
				len(bt.Enum.fields),
				.Token_Invalid,
			)

			is_sparse := false
			if at.tag != nil {
				assert(at.tag.kind == .Ast_BasicDirective)
				name := at.tag.BasicDirective.name.string
				if name == "sparse" {
					is_sparse = true
				} else {
					error(
						at.tag,
						"Invalid tag applied to an enumerated array, got #%s",
						name,
					)
				}
			}

			if !is_sparse && t.EnumeratedArray.count > i64(len(bt.Enum.fields)) {
				begin_error_block()
				defer end_error_block()

				error(
					e,
					"Non-contiguous enumeration used as an index in an enumerated array",
				)
				ea_count := i64(t.EnumeratedArray.count)
				enum_count := i64(len(bt.Enum.fields))
				error_line("\tenumerated array length: %d\n", ea_count)
				error_line("\tenum field count: %d\n", enum_count)
				error_line(
					"\tSuggestion: prepend #sparse to the enumerated array to allow for non-contiguous elements\n",
				)
				if 2 * enum_count < ea_count {
					error_line(
						"\tWarning: the number of named elements is much smaller than the length of the array, are you sure this is what you want?\n",
					)
					error_line(
						"\t         this warning will be removed if #sparse is applied\n",
					)
				}
			}
			t.EnumeratedArray.is_sparse = is_sparse

			type^ = t

			return
		}

		// Track user input and recovery value seperate, since both could be '0'
		count_recovered := false
		if count < 0 {
			error(
				at.count,
				"? can only be used in conjunction with compound literals",
			)
			count = 0
			count_recovered = true
		}

		if at.tag != nil {
			assert(at.tag.kind == .Ast_BasicDirective)
			name := at.tag.BasicDirective.name.string
			if name == "soa" {
				type^ = make_soa_struct_fixed(
					ctx,
					e,
					at.elem,
					elem,
					count,
					generic_type,
				)
			} else if name == "simd" {
				if !is_type_valid_vector_elem(elem) && !is_type_polymorphic(elem) {
					str := type_to_string(elem)
					error(
						at.elem,
						"Invalid element type for #simd, expected an integer, float, boolean, or 'rawptr' with no specific endianness, got '%s'",
						strings.to_string(str),
					)
					gb_string_free(str)
					type^ = alloc_type_array(elem, count, generic_type)
					return
				}

				if generic_type != nil {
					// Ignore
				} else if count < 1 || !is_power_of_two(count) {
					type^ = alloc_type_array(elem, count, generic_type)
					if count_recovered {
						return
					}
					// a polymorphic value used as the count is still unresolved while the
					// signature is checked and reads as 0; only a written count is constant
					if ctx.disallow_polymorphic_return_types &&
					   o.mode != .Addressing_Constant {
						return
					}
					error(
						at.count,
						"Invalid length for #simd, expected a power of two length, got '%d'",
						count,
					)
					return
				}

				type^ = alloc_type_simd_vector(count, elem, generic_type)

				if count > SIMD_ELEMENT_COUNT_MAX {
					error(
						at.count,
						"#simd support a maximum element count of %d, got %d",
						SIMD_ELEMENT_COUNT_MAX,
						count,
					)
				}
			} else {
				error(at.tag, "Invalid tag applied to array, got #%s", name)
				type^ = alloc_type_array(elem, count, generic_type)
			}
		} else {
			type^ = alloc_type_array(elem, count, generic_type)
		}
	} else {
		elem := check_type(ctx, at.elem)

		if at.tag != nil {
			assert(at.tag.kind == .Ast_BasicDirective)
			name := at.tag.BasicDirective.name.string
			if name == "soa" {
				type^ = make_soa_struct_slice(ctx, e, at.elem, elem)
			} else {
				error(at.tag, "Invalid tag applied to array, got #%s", name)
				type^ = alloc_type_slice(elem)
			}
		} else {
			type^ = alloc_type_slice(elem)
		}
	}
}
check_type_internal :: proc(
	ctx: ^CheckerContext,
	e: ^Ast,
	type: ^^Type,
	named_type: ^Type,
) -> bool {
	assert(type != nil)
	if e == nil {
		type^ = t_invalid
		return true
	}

	#partial switch e.kind {
	case .Ast_Ident:
		i := &e.Ident
		o: Operand
		entity := check_ident(ctx, &o, e, named_type, nil, false)
		_ = entity

		err_str: gbString
		defer gb_string_free(err_str)

		#partial switch o.mode {
		case .Addressing_Invalid:
		case .Addressing_Type:
			type^ = o.type
			if !ctx.in_polymorphic_specialization {
				t := base_type(o.type)
				if t != nil && is_type_polymorphic_record_unspecialized(t) {
					err_str = expr_to_string(e)
					error(
						e,
						"Invalid use of a non-specialized polymorphic type '%s'",
						strings.to_string(err_str),
					)
					return true
				}
			}
			return true

		case .Addressing_NoValue:
			err_str = expr_to_string(e)
			error(e, "'%s' used as a type", strings.to_string(err_str))

		case:
			err_str = expr_to_string(e)
			error(
				e,
				"'%s' used as a type when not a type",
				strings.to_string(err_str),
			)
		}

	case .Ast_HelperType:
		ht := &e.HelperType
		return check_type_internal(ctx, ht.type, type, named_type)

	case .Ast_DistinctType:
		dt := &e.DistinctType
		error(e, "Invalid use of a distinct type")
		// NOTE(bill): Treat it as a HelperType to remove errors
		return check_type_internal(ctx, dt.type, type, named_type)

	case .Ast_TypeidType:
		tt := &e.TypeidType
		e.tav.mode = .Addressing_Type
		e.tav.type = t_typeid
		type^ = t_typeid
		set_base_type(named_type, type^)
		return true

	case .Ast_PolyType:
		pt := &e.PolyType
		ident := pt.type
		if ident.kind != .Ast_Ident {
			error(ident, "Expected an identifier after the $")
			type^ = t_invalid
			return false
		}

		token := ident.Ident.token
		specific: ^Type
		if pt.specialization != nil {
			c := ctx^
			c.in_polymorphic_specialization = true

			s := pt.specialization
			specific = check_type(&c, s)
		}
		t := alloc_type_generic(ctx.scope, 0, ident.Ident.interned, specific)
		if ctx.allow_polymorphic_types {
			if ctx.disallow_polymorphic_return_types {
				error(
					ident,
					"Undeclared polymorphic parameter '%s' in return type",
					token.string,
				)
			}
			ps := ctx.polymorphic_scope
			s := ctx.scope
			entity_scope := s
			if ps != nil && ps != s {
				// TODO(bill): Is this check needed?
				// GB_ASSERT_MSG(is_scope_an_ancestor(ps, s) >= 0);
				entity_scope = ps
			}
			e := alloc_entity_type_name(entity_scope, token, t)
			t.Generic.entity = e
			e.TypeName.is_type_alias = true
			sync.atomic_store(&e.state, EntityState_Resolved)
			add_entity(ctx, ps, ident, e)
			add_entity(ctx, s, ident, e)
		} else {
			error(
				ident,
				"Invalid use of a polymorphic parameter '$%s'",
				token.string,
			)
			type^ = t_invalid
			return false
		}
		type^ = t
		set_base_type(named_type, type^)
		return true

	case .Ast_SelectorExpr:
		se := &e.SelectorExpr
		o: Operand
		check_selector(ctx, &o, e, nil)

		err_str: gbString
		#partial switch o.mode {
		case .Addressing_Invalid:
		case .Addressing_Type:
			assert(o.type != nil)
			type^ = o.type
			return true
		case .Addressing_NoValue:
			err_str = expr_to_string(e)
			error(e, "'%s' used as a type", strings.to_string(err_str))
			gb_string_free(err_str)
		case:
			err_str = expr_to_string(e)
			error(e, "'%s' is not a type", strings.to_string(err_str))
			gb_string_free(err_str)
		}

	case .Ast_ParenExpr:
		pe := &e.ParenExpr
		if pe.expr == nil {
			error(e, "Expected an expression or type within the parentheses")
			type^ = t_invalid
			return true
		}
		type^ = check_type_expr(ctx, pe.expr, named_type)
		set_base_type(named_type, type^)
		return true

	case .Ast_UnaryExpr:
		ue := &e.UnaryExpr
		#partial switch ue.op.kind {
		case .Token_Pointer:
			elem := check_type(ctx, ue.expr)
			type^ = alloc_type_pointer(elem)
			set_base_type(named_type, type^)
			return true
		}

	case .Ast_PointerType:
		pt := &e.PointerType
		c := ctx^

		c.type_path = new_checker_type_path()
		defer destroy_checker_type_path(c.type_path)

		elem := t_invalid
		o: Operand

		if unparen_expr(pt.type) == nil {
			error(e, "Invalid pointer type")
			return false
		}

		check_expr_or_type(&c, &o, pt.type, nil)
		if o.mode != .Addressing_Invalid && o.mode != .Addressing_Type {
			if o.mode == .Addressing_Variable {
				s := expr_to_string(pt.type)
				error(
					e,
					"^ is used for pointer types, did you mean '&%s'?",
					strings.to_string(s),
				)
				gb_string_free(s)
			} else if is_type_pointer(o.type) {
				s := expr_to_string(pt.type)
				error(
					e,
					"^ is used for pointer types, did you mean a dereference: '%s^'?",
					strings.to_string(s),
				)
				gb_string_free(s)
			} else {
				// NOTE(bill): call check_type_expr again to get a consistent error message
				elem = check_type_expr(&c, pt.type, nil)
			}
		} else {
			elem = o.type
		}

		if !ctx.in_polymorphic_specialization &&
		   ctx.disallow_polymorphic_return_types {
			t := base_type(elem)
			if t != nil &&
			   unparen_expr(pt.type).kind == .Ast_Ident &&
			   is_type_polymorphic_record_unspecialized(t) {
				err_str := expr_to_string(e)
				error(
					e,
					"Invalid use of a non-specialized polymorphic type '%s'",
					strings.to_string(err_str),
				)
				gb_string_free(err_str)
			}
		}

		if pt.tag != nil {
			assert(pt.tag.kind == .Ast_BasicDirective)
			name := pt.tag.BasicDirective.name.string
			if name == "soa" {
				// TODO(bill): generic #soa pointers
				if is_type_soa_struct(elem) {
					type^ = alloc_type_soa_pointer(elem)
				} else {
					error(
						pt.tag,
						"#soa pointers require an #soa record type as the element",
					)
					type^ = alloc_type_pointer(elem)
				}
			} else {
				error(pt.tag, "Invalid tag applied to pointer, got #%s", name)
				type^ = alloc_type_pointer(elem)
			}
		} else {
			type^ = alloc_type_pointer(elem)
		}
		set_base_type(named_type, type^)
		return true

	case .Ast_MultiPointerType:
		pt := &e.MultiPointerType
		type^ = alloc_type_multi_pointer(check_type(ctx, pt.type))
		set_base_type(named_type, type^)
		return true

	case .Ast_RelativeType:
		rt := &e.RelativeType
		error(
			e,
			"#relative types have been removed from the compiler. Prefer \"core:relative\".",
		)
		type^ = t_invalid
		set_base_type(named_type, type^)
		return true

	case .Ast_ArrayType:
		at := &e.ArrayType
		check_array_type_internal(ctx, e, type, named_type)
		set_base_type(named_type, type^)
		return true

	case .Ast_DynamicArrayType:
		dat := &e.DynamicArrayType
		elem := check_type(ctx, dat.elem)
		if dat.tag != nil {
			assert(dat.tag.kind == .Ast_BasicDirective)
			name := dat.tag.BasicDirective.name.string
			if name == "soa" {
				type^ = make_soa_struct_dynamic_array(ctx, e, dat.elem, elem)
			} else {
				error(dat.tag, "Invalid tag applied to dynamic array, got #%s", name)
				type^ = alloc_type_dynamic_array(elem)
			}
		} else {
			type^ = alloc_type_dynamic_array(elem)
		}
		set_base_type(named_type, type^)

		return true

	case .Ast_FixedCapacityDynamicArrayType:
		dat := &e.FixedCapacityDynamicArrayType
		o: Operand
		capacity := check_array_count(ctx, &o, dat.capacity)
		generic_type: ^Type
		if o.mode == .Addressing_Type && o.type.kind == .Type_Generic {
			generic_type = o.type
		}

		if capacity < 0 {
			error(
				dat.capacity,
				"? can only be used in conjunction with compound literals of fixed-length arrays",
			)
			capacity = 0
		}

		elem := check_type(ctx, dat.elem)
		if dat.tag != nil {
			assert(dat.tag.kind == .Ast_BasicDirective)
			name := dat.tag.BasicDirective.name.string
			if name == "soa" {
				type^ = make_soa_struct_fixed_capacity_dynamic_array(
					ctx,
					e,
					dat.elem,
					elem,
					capacity,
					generic_type,
				)
				set_base_type(named_type, type^)
				return true
			}
			error(
				dat.tag,
				"Invalid tag applied to fixed capacity dynamic array, got #%s",
				name,
			)
		}
		type^ = alloc_type_fixed_capacity_dynamic_array(
			elem,
			capacity,
			generic_type,
		)
		set_base_type(named_type, type^)
		return true

	case .Ast_StructType:
		st := &e.StructType
		c := ctx^
		c.in_polymorphic_specialization = false
		c.type_level += 1

		type^ = alloc_type_struct()
		set_base_type(named_type, type^)
		check_open_scope(&c, e)
		check_struct_type(&c, type^, e, nil, named_type, nil, nil)
		check_close_scope(&c)
		type^.Struct.node = e
		return true

	case .Ast_UnionType:
		ut := &e.UnionType
		c := ctx^
		c.in_polymorphic_specialization = false
		c.type_level += 1

		type^ = alloc_type_union()
		set_base_type(named_type, type^)
		check_open_scope(&c, e)
		check_union_type(&c, type^, e, nil, named_type, nil, nil)
		check_close_scope(&c)
		type^.Union.node = e
		return true

	case .Ast_EnumType:
		et := &e.EnumType
		ips := ctx.in_polymorphic_specialization
		defer ctx.in_polymorphic_specialization = ips
		ctx.in_polymorphic_specialization = false
		ctx.in_enum_type = true

		type^ = alloc_type_enum()
		set_base_type(named_type, type^)
		check_open_scope(ctx, e)
		check_enum_type(ctx, type^, named_type, e)
		check_close_scope(ctx)
		type^.Enum.node = e

		ctx.in_enum_type = false
		return true

	case .Ast_BitSetType:
		bs := &e.BitSetType
		type^ = alloc_type_bit_set()
		set_base_type(named_type, type^)
		check_bit_set_type(ctx, type^, named_type, e)
		return true

	case .Ast_BitFieldType:
		bf := &e.BitFieldType
		ips := ctx.in_polymorphic_specialization
		defer ctx.in_polymorphic_specialization = ips
		ctx.in_polymorphic_specialization = false

		type^ = alloc_type_bit_field()
		set_base_type(named_type, type^)
		check_open_scope(ctx, e)
		check_bit_field_type(ctx, type^, named_type, e)
		check_close_scope(ctx)
		type^.BitField.node = e
		return true

	case .Ast_ProcType:
		pt := &e.ProcType
		ips := ctx.in_polymorphic_specialization
		defer ctx.in_polymorphic_specialization = ips
		ctx.in_polymorphic_specialization = false

		type^ = alloc_type(.Type_Proc)
		set_base_type(named_type, type^)
		check_open_scope(ctx, e)
		check_procedure_type(ctx, type^, e, nil)
		check_close_scope(ctx)
		return true

	case .Ast_MapType:
		mt := &e.MapType
		ips := ctx.in_polymorphic_specialization
		defer ctx.in_polymorphic_specialization = ips
		ctx.in_polymorphic_specialization = false

		type^ = alloc_type(.Type_Map)
		set_base_type(named_type, type^)
		check_map_type(ctx, type^, e)
		return true

	case .Ast_CallExpr:
		ce := &e.CallExpr
		o: Operand
		check_expr_or_type(ctx, &o, e, nil)
		if o.mode == .Addressing_Type {
			type^ = o.type
			set_base_type(named_type, type^)
			return true
		}

	case .Ast_TernaryIfExpr:
		te := &e.TernaryIfExpr
		o: Operand
		check_expr_or_type(ctx, &o, e, nil)
		if o.mode == .Addressing_Type {
			type^ = o.type
			set_base_type(named_type, type^)
			return true
		}

	case .Ast_TernaryWhenExpr:
		te := &e.TernaryWhenExpr
		o: Operand
		check_expr_or_type(ctx, &o, e, nil)
		if o.mode == .Addressing_Type {
			type^ = o.type
			set_base_type(named_type, type^)
			return true
		}

	case .Ast_MatrixType:
		mt := &e.MatrixType
		check_matrix_type(ctx, type, e)
		set_base_type(named_type, type^)
		return true

	case:
		o: Operand
		check_expr_base(ctx, &o, e, nil)

		if o.mode == .Addressing_Constant && o.value.kind == .ExactValue_Typeid {
			t := o.value.value_typeid
			if t != nil && t != t_invalid {
				type^ = t
				return true
			}
		}
	}

	type^ = t_invalid
	return false
}
check_type :: proc(ctx: ^CheckerContext, e: ^Ast) -> ^Type {
	c := ctx^
	c.type_path = new_checker_type_path()
	defer destroy_checker_type_path(c.type_path)

	return check_type_expr(&c, e, nil)
}
check_type_expr :: proc(
	ctx: ^CheckerContext,
	e: ^Ast,
	named_type: ^Type,
) -> ^Type {
	type: ^Type
	ok := check_type_internal(ctx, e, &type, named_type)

	if !ok {
		err_str := expr_to_string(e)
		defer gb_string_free(err_str)

		begin_error_block()
		error(e, "'%s' is not a type", strings.to_string(err_str))

		type = t_invalid

		// NOTE(bill): Check for common mistakes from C programmers
		// e.g. T[] and T[N]
		// e.g. *T
		node := unparen_expr(e)
		if node != nil && node.kind == Ast_IndexExpr {
			index_str: gbString
			if node.IndexExpr.index != nil {
				index_str = expr_to_string(node.IndexExpr.index)
			}
			defer gb_string_free(index_str)

			type_str := expr_to_string(node.IndexExpr.expr)
			defer gb_string_free(type_str)

			error_line(
				"\tSuggestion: Did you mean '[%s]%s'?\n",
				strings.to_string(index_str),
				strings.to_string(type_str),
			)
			end_error_block()

			// NOTE(bill): Minimize error propagation of bad array syntax by treating this like a type
			if node.IndexExpr.expr != nil {
				pseudo_array_expr := ast_array_type(
					Ast_file(e),
					ast_token(node.IndexExpr.expr),
					node.IndexExpr.index,
					node.IndexExpr.expr,
				)
				check_array_type_internal(ctx, pseudo_array_expr, &type, nil)
			}
		} else if node != nil &&
		   node.kind == Ast_UnaryExpr &&
		   node.UnaryExpr.op.kind == Token_Mul {
			type_str := expr_to_string(node.UnaryExpr.expr)
			defer gb_string_free(type_str)

			error_line(
				"\tSuggestion: Did you mean '^%s'?\n",
				strings.to_string(type_str),
			)
			end_error_block()

			// NOTE(bill): Minimize error propagation of bad array syntax by treating this like a type
			if node.UnaryExpr.expr != nil {
				pseudo_pointer_expr := ast_pointer_type(
					Ast_file(e),
					ast_token(node.UnaryExpr.expr),
					node.UnaryExpr.expr,
				)
				return check_type_expr(ctx, pseudo_pointer_expr, named_type)
			}
		} else {
			end_error_block()
		}
	}

	if type == nil {
		type = t_invalid
	}

	if type.kind == Type_Named && type.Named.base == nil {
		// IMPORTANT TODO(bill): Is this a serious error?!
		// #if 0
		// error(e, "Invalid type definition of '%.*s'", LIT(type->Named.name));
		// #endif
		if type.Named.type_name.TypeName.is_type_alias {
			// NOTE(laytan): keep it null, type declaration is a mini "cycle" to be filled later.
		} else {
			type.Named.base = t_invalid
		}
	}

	if is_type_polymorphic(type) {
		sync.atomic_or(&type.flags, TypeFlag_Polymorphic)} else if is_type_polymorphic(type, true) {
		sync.atomic_or(&type.flags, TypeFlag_PolySpecialized)}

	// #if 0
	// if (!ctx->allow_polymorphic_types && is_type_polymorphic(type)) {
	// 	gbString str = type_to_string(type);
	// 	error(e, "Invalid use of a polymorphic type '%s'", str);
	// 	gb_string_free(str);
	// 	type = t_invalid;
	// }
	// #endif

	if (type.kind == Type_Named && base_type(type) == nil) ||
	   is_type_typed(type) {
		add_type_and_value(ctx, e, Addressing_Type, type, empty_exact_value)
	} else {
		name := type_to_string(type)
		error(e, "Invalid type definition of %s", strings.to_string(name))
		gb_string_free(name)
		type = t_invalid
	}
	set_base_type(named_type, type)

	check_rtti_type_disallowed(
		e,
		type,
		"Use of a type, %s, which has been disallowed",
	)

	return type
}

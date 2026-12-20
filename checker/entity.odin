package checker

import "core:sync"

has_parameter_value :: proc(param_value: ParameterValue) -> bool {
	if param_value.kind != ParameterValue_Invalid {return true}
	if param_value.original_ast_expr != nil {return true}
	return false
}

create_type_name_obj_c_metadata :: proc() -> ^TypeNameObjCMetadata {
	md := permanent_alloc_item(TypeNameObjCMetadata)
	md.mutex = permanent_alloc_item(BlockingMutex)
	md.type_entries = make([dynamic]TypeNameObjCMetadataEntry, heap_allocator())
	md.value_entries = make([dynamic]TypeNameObjCMetadataEntry, heap_allocator())
	return md
}

entity_interned_name :: proc(entity: ^Entity) -> InternedString {
	name := InternedString {
		value = sync.atomic_load(&entity.interned_name.value),
	}
	if name.value == 0 {
		name = string_interner_insert(entity.token.string)
		sync.atomic_store(&entity.interned_name.value, name.value)
		sync.atomic_store(&entity.interned_name_hash, interned_string_hash(name))
	}
	return name
}

asm_template_entity_decl_default :: proc(
	entity: ^Entity,
) -> AsmTemplateEntityDecl {
	ed: AsmTemplateEntityDecl
	ed.kind = AsmTemplateEntityDecl_Register
	if is_type_internally_pointer_like(
		entity.type,
	) {ed.kind = AsmTemplateEntityDecl_Memory}
	ed.reg_class = check_asm_reg_class_from_type(entity.type)
	ed.entity = entity
	ed.total_index = -1
	ed.param_index = -1
	ed.result_index = -1
	ed.tie = -1
	ed.view_of = -1
	ed.view_bits = 0
	return ed
}

is_entity_kind_exported :: proc(
	kind: EntityKind,
	allow_builtin: bool = false,
) -> bool {
	#partial switch kind {
	case Entity_Builtin:
		return allow_builtin
	case Entity_ImportName, Entity_LibraryName, Entity_Nil:
		return false
	}
	return true
}

is_entity_exported :: proc(e: ^Entity, allow_builtin: bool = false) -> bool {
	assert(e != nil)
	if !is_entity_kind_exported(e.kind, allow_builtin) {return false}
	if sync.atomic_load(&e.flags) & EntityFlag_NotExported != 0 {return false}
	if e.file != nil &&
	   e.file.flags & (AstFile_IsPrivatePkg | AstFile_IsPrivateFile) !=
		   0 {return false}
	name := e.token.string
	switch len(name) {
	case 0:
		return false
	case 1:
		return name[0] != '_'
	}
	return true
}

entity_has_deferred_procedure :: proc(e: ^Entity) -> bool {
	assert(e != nil)
	if e.kind ==
	   Entity_Procedure {return e.Procedure.deferred_procedure.entity != nil}
	return false
}

global_entity_id: u64
@(thread_local)
entity_id_next: u64
@(thread_local)
entity_id_end: u64

next_entity_id :: proc() -> u64 {
	if entity_id_next == entity_id_end {
		ENTITY_ID_BLOCK :: 1024
		entity_id_next = sync.atomic_add_explicit(
			&global_entity_id,
			ENTITY_ID_BLOCK,
			.Relaxed,
		)
		entity_id_end = entity_id_next + ENTITY_ID_BLOCK
	}
	old := entity_id_next
	entity_id_next += 1
	return 1 + old
}

// NOTE(bill): This exists to allow for bulk allocations of entities all at once to improve performance for type generation
alloc_entity :: proc(
	kind: EntityKind,
	scope: ^Scope,
	token: Token,
	type: ^Type,
) -> ^Entity {
	entity := permanent_alloc_item(Entity)
	entity.kind = kind
	sync.atomic_store(&entity.state, EntityState_Unresolved)
	entity.scope = scope
	entity.token = token
	entity.type = type
	entity.id = next_entity_id()
	if token.pos.file_id !=
	   0 {entity.file = thread_unsafe_get_ast_file_from_id(token.pos.file_id)}
	entity_interned_name(entity)
	return entity
}

alloc_entity_variable :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	state: EntityState = EntityState_Unresolved,
) -> ^Entity {
	entity := alloc_entity(Entity_Variable, scope, token, type)
	sync.atomic_store(&entity.state, state)
	return entity
}

alloc_entity_using_variable :: proc(
	parent: ^Entity,
	token: Token,
	type: ^Type,
	using_expr: ^Ast,
) -> ^Entity {
	assert(parent != nil)
	token := token
	token.pos = parent.token.pos
	column_type := soa_using_column_type(parent.type, type)
	type := type
	if column_type != nil {type = column_type}
	entity := alloc_entity(Entity_Variable, parent.scope, token, type)
	entity.using_parent = parent
	sync.atomic_store_explicit(
		&entity.parent_proc_decl,
		sync.atomic_load(&parent.parent_proc_decl),
		.Relaxed,
	)
	entity.using_expr = using_expr
	sync.atomic_or(&entity.flags, EntityFlag_Using)
	sync.atomic_or(&entity.flags, EntityFlag_Used)
	if column_type != nil {sync.atomic_or(&entity.flags, EntityFlag_Value)}
	sync.atomic_store(&entity.state, EntityState_Resolved)
	return entity
}

alloc_entity_constant :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	value: ExactValue,
) -> ^Entity {
	entity := alloc_entity(Entity_Constant, scope, token, type)
	entity.Constant.value = value
	return entity
}

alloc_entity_type_name :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	state: EntityState = EntityState_Unresolved,
) -> ^Entity {
	entity := alloc_entity(Entity_TypeName, scope, token, type)
	sync.atomic_store(&entity.state, state)
	return entity
}

alloc_entity_param :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	is_using: bool,
	is_value: bool,
) -> ^Entity {
	entity := alloc_entity_variable(scope, token, type, EntityState_Resolved)
	sync.atomic_or(&entity.flags, EntityFlag_Used)
	sync.atomic_or(&entity.flags, EntityFlag_Param)
	if is_using {sync.atomic_or(&entity.flags, EntityFlag_Using)}
	if is_value {sync.atomic_or(&entity.flags, EntityFlag_Value)}
	return entity
}

alloc_entity_const_param :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	value: ExactValue,
	poly_const: bool,
) -> ^Entity {
	entity := alloc_entity_constant(scope, token, type, value)
	sync.atomic_or(&entity.flags, EntityFlag_Used)
	if poly_const {sync.atomic_or(&entity.flags, EntityFlag_PolyConst)}
	sync.atomic_or(&entity.flags, EntityFlag_Param)
	return entity
}

alloc_entity_field :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	is_using: bool,
	field_index: i32,
	state: EntityState = EntityState_Unresolved,
) -> ^Entity {
	entity := alloc_entity_variable(scope, token, type, state)
	entity.Variable.field_index = field_index
	if is_using {sync.atomic_or(&entity.flags, EntityFlag_Using)}
	sync.atomic_or(&entity.flags, EntityFlag_Field)
	return entity
}

alloc_entity_array_elem :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	field_index: i32,
) -> ^Entity {
	entity := alloc_entity_variable(scope, token, type)
	entity.Variable.field_index = field_index
	sync.atomic_or(&entity.flags, EntityFlag_Field)
	sync.atomic_or(&entity.flags, EntityFlag_ArrayElem)
	sync.atomic_store(&entity.state, EntityState_Resolved)
	return entity
}

alloc_entity_procedure :: proc(
	scope: ^Scope,
	token: Token,
	signature_type: ^Type,
	tags: u64 = 0,
) -> ^Entity {
	entity := alloc_entity(Entity_Procedure, scope, token, signature_type)
	entity.Procedure.tags = tags
	return entity
}

alloc_entity_proc_group :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
) -> ^Entity {
	entity := alloc_entity(Entity_ProcGroup, scope, token, type)
	return entity
}

alloc_entity_import_name :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	path: string,
	name: string,
	import_scope: ^Scope,
) -> ^Entity {
	entity := alloc_entity(Entity_ImportName, scope, token, type)
	entity.ImportName.path = path
	entity.ImportName.name = name
	entity.ImportName.scope = import_scope
	sync.atomic_store(&entity.state, EntityState_Resolved)
	return entity
}

alloc_entity_library_name :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	paths: []string,
	name: string,
) -> ^Entity {
	entity := alloc_entity(Entity_LibraryName, scope, token, type)
	entity.LibraryName.paths = paths
	entity.LibraryName.name = name
	sync.atomic_store(&entity.state, EntityState_Resolved)
	return entity
}

alloc_entity_asm_template :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	node: ^Ast,
) -> ^Entity {
	assert(node.kind == Ast_AsmTemplate)
	entity := alloc_entity(Entity_AsmTemplate, scope, token, type)
	entity.AsmTemplate.node = node
	return entity
}

alloc_entity_nil :: proc(name: string, type: ^Type) -> ^Entity {
	entity := alloc_entity(Entity_Nil, nil, make_token_ident(name), type)
	return entity
}

alloc_entity_label :: proc(
	scope: ^Scope,
	token: Token,
	type: ^Type,
	node: ^Ast,
	parent: ^Ast,
) -> ^Entity {
	entity := alloc_entity(Entity_Label, scope, token, type)
	entity.Label.node = node
	entity.Label.parent = parent
	entity.Label.asm_block_index = -1
	sync.atomic_store(&entity.state, EntityState_Resolved)
	return entity
}

alloc_entity_dummy_variable :: proc(scope: ^Scope, token: Token) -> ^Entity {
	token := token
	token.string = "_"
	return alloc_entity_variable(scope, token, nil)
}

strip_entity_wrapping__Entity :: proc(e: ^Entity) -> ^Entity {
	if e == nil {return nil}
	if e.kind != Entity_Constant {return e}
	if e.Constant.value.kind ==
	   ExactValue_Procedure {return strip_entity_wrapping(e.Constant.value.value_procedure)}
	return e
}

strip_entity_wrapping__Ast :: proc(expr: ^Ast) -> ^Entity {
	e := entity_from_expr(expr)
	return strip_entity_wrapping(e)
}

strip_entity_wrapping :: proc {
	strip_entity_wrapping__Entity,
	strip_entity_wrapping__Ast,
}

is_entity_local_variable :: proc(e: ^Entity) -> bool {
	if e == nil {return false}
	if e.kind != Entity_Variable {return false}
	if e.Variable.is_global {return false}
	if e.scope == nil {return true}
	if sync.atomic_load(&e.flags) &
		   (EntityFlag_ForValue | EntityFlag_SwitchValue | EntityFlag_Static) !=
	   0 {return false}
	return(
		(sync.atomic_load(&e.scope.flags) &~ ScopeFlag_ContextDefined) == 0 ||
		(sync.atomic_load(&e.scope.flags) & ScopeFlag_Proc) != 0 \
	)
}

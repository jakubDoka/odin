package checker

EntityFlag :: u64

EntityFlag_Visited :: 1 << 0
EntityFlag_Used :: 1 << 1
EntityFlag_Using :: 1 << 2
EntityFlag_Field :: 1 << 3
EntityFlag_Param :: 1 << 4
EntityFlag_Result :: 1 << 5
EntityFlag_ArrayElem :: 1 << 6
EntityFlag_ArraySwizzle :: 1 << 7
EntityFlag_Ellipsis :: 1 << 8
EntityFlag_NoAlias :: 1 << 9
EntityFlag_TypeField :: 1 << 10
EntityFlag_Value :: 1 << 11
EntityFlag_BitFieldField :: 1 << 12

EntityFlag_NoCapture :: 1 << 13 // #no_capture

EntityFlag_PolyConst :: 1 << 15
EntityFlag_NotExported :: 1 << 16
EntityFlag_ConstInput :: 1 << 17

EntityFlag_Static :: 1 << 18

EntityFlag_ImplicitReference :: 1 << 19 // NOTE(bill): equivalent to `const &` in C++

EntityFlag_SoaPtrField :: 1 << 20 // a column of `#soa[]T` or `#soa[dynamic]T`, or the value of a for-in loop over an #soa array

EntityFlag_ProcBodyChecked :: 1 << 21

EntityFlag_CVarArg :: 1 << 22
EntityFlag_NoBroadcast :: 1 << 23
EntityFlag_AnyInt :: 1 << 24

EntityFlag_Disabled :: 1 << 25
EntityFlag_Cold :: 1 << 26 // procedure is rarely called

EntityFlag_Lazy :: 1 << 27 // Lazily type checked

EntityFlag_ForValue :: 1 << 28
EntityFlag_SwitchValue :: 1 << 29

EntityFlag_Test :: 1 << 30
EntityFlag_Init :: 1 << 31
EntityFlag_Subtype :: 1 << 32
EntityFlag_Fini :: 1 << 33
EntityFlag_PolyConstArg :: 1 << 34 // passed to a `$` parameter, so a local procedure may be called outside its parent
EntityFlag_SoaSplit :: 1 << 35

EntityFlag_CustomLinkName :: 1 << 40
EntityFlag_CustomLinkage_Internal :: 1 << 41
EntityFlag_CustomLinkage_Strong :: 1 << 42
EntityFlag_CustomLinkage_Weak :: 1 << 43
EntityFlag_CustomLinkage_LinkOnce :: 1 << 44

EntityFlag_Require :: 1 << 50
EntityFlag_ByPtr :: 1 << 51 // enforce parameter is passed by pointer

EntityFlag_Overridden :: 1 << 63

EntityFlags_IsSubtype :: EntityFlag_Using | EntityFlag_Subtype

EntityState :: enum u32 {
	EntityState_Unresolved = 0,
	EntityState_InProgress = 1,
	EntityState_Resolved   = 2,
}

EntityState_Unresolved :: EntityState.EntityState_Unresolved
EntityState_InProgress :: EntityState.EntityState_InProgress
EntityState_Resolved :: EntityState.EntityState_Resolved

ParameterValueKind :: enum i32 {
	ParameterValue_Invalid,
	ParameterValue_Constant,
	ParameterValue_Nil,
	ParameterValue_Location,
	ParameterValue_Expression,
	ParameterValue_Value,
}

ParameterValue_Invalid :: ParameterValueKind.ParameterValue_Invalid
ParameterValue_Constant :: ParameterValueKind.ParameterValue_Constant
ParameterValue_Nil :: ParameterValueKind.ParameterValue_Nil
ParameterValue_Location :: ParameterValueKind.ParameterValue_Location
ParameterValue_Expression :: ParameterValueKind.ParameterValue_Expression
ParameterValue_Value :: ParameterValueKind.ParameterValue_Value

ParameterValue :: struct {
	kind:              ParameterValueKind,
	original_ast_expr: ^Ast,
	proc_entity:       ^Entity,
	using _:           struct #raw_union {
		value:     ExactValue,
		ast_value: ^Ast,
	},
}

EntityConstantFlags :: u32

EntityConstantFlag_ImplicitEnumValue :: 1 << 0

ProcedureOptimizationMode :: enum u8 {
	ProcedureOptimizationMode_Default,
	ProcedureOptimizationMode_None,
	ProcedureOptimizationMode_FavorSize,
}

ProcedureOptimizationMode_Default ::
	ProcedureOptimizationMode.ProcedureOptimizationMode_Default
ProcedureOptimizationMode_None ::
	ProcedureOptimizationMode.ProcedureOptimizationMode_None
ProcedureOptimizationMode_FavorSize ::
	ProcedureOptimizationMode.ProcedureOptimizationMode_FavorSize

// see `@(futex=...)`
ProcedureFutex :: enum u8 {
	ProcedureFutex_None,
	ProcedureFutex_Wait,
	ProcedureFutex_Wake,
}

ProcedureFutex_None :: ProcedureFutex.ProcedureFutex_None
ProcedureFutex_Wait :: ProcedureFutex.ProcedureFutex_Wait
ProcedureFutex_Wake :: ProcedureFutex.ProcedureFutex_Wake

TypeNameObjCMetadataEntry :: struct {
	interned: InternedString,
	entity:   ^Entity,
}

TypeNameObjCMetadata :: struct {
	mutex:         ^BlockingMutex,
	type_entries:  [dynamic]TypeNameObjCMetadataEntry,
	value_entries: [dynamic]TypeNameObjCMetadataEntry,
}

AsmTemplateEntityDeclKind :: enum u8 {
	AsmTemplateEntityDecl_Invalid,
	AsmTemplateEntityDecl_Register,
	AsmTemplateEntityDecl_Memory,
	AsmTemplateEntityDecl_Immediate,
	AsmTemplateEntityDecl_COUNT,
}

AsmTemplateEntityDecl_Invalid ::
	AsmTemplateEntityDeclKind.AsmTemplateEntityDecl_Invalid
AsmTemplateEntityDecl_Register ::
	AsmTemplateEntityDeclKind.AsmTemplateEntityDecl_Register
AsmTemplateEntityDecl_Memory ::
	AsmTemplateEntityDeclKind.AsmTemplateEntityDecl_Memory
AsmTemplateEntityDecl_Immediate ::
	AsmTemplateEntityDeclKind.AsmTemplateEntityDecl_Immediate
AsmTemplateEntityDecl_COUNT ::
	AsmTemplateEntityDeclKind.AsmTemplateEntityDecl_COUNT

AsmTemplateEntityDeclParamGroup :: enum u8 {
	AsmTemplateEntityDeclParamGroup_Unknown,
	AsmTemplateEntityDeclParamGroup_Input,
	AsmTemplateEntityDeclParamGroup_Output,
	AsmTemplateEntityDeclParamGroup_Scratch,
	AsmTemplateEntityDeclParamGroup_COUNT,
}

AsmTemplateEntityDeclParamGroup_Unknown ::
	AsmTemplateEntityDeclParamGroup.AsmTemplateEntityDeclParamGroup_Unknown
AsmTemplateEntityDeclParamGroup_Input ::
	AsmTemplateEntityDeclParamGroup.AsmTemplateEntityDeclParamGroup_Input
AsmTemplateEntityDeclParamGroup_Output ::
	AsmTemplateEntityDeclParamGroup.AsmTemplateEntityDeclParamGroup_Output
AsmTemplateEntityDeclParamGroup_Scratch ::
	AsmTemplateEntityDeclParamGroup.AsmTemplateEntityDeclParamGroup_Scratch
AsmTemplateEntityDeclParamGroup_COUNT ::
	AsmTemplateEntityDeclParamGroup.AsmTemplateEntityDeclParamGroup_COUNT

AsmTemplateEntityDecl :: struct {
	entity:       ^Entity,
	tied_entity:  ^Entity,
	kind:         AsmTemplateEntityDeclKind,
	param_group:  AsmTemplateEntityDeclParamGroup,
	reg_class:    AsmRegClass,
	pin:          string,
	pin_flag:     string, // e.g. %flags.zf
	total_index:  i32,
	param_index:  i32, // index into the Proc signature's params (inputs), else -1
	result_index: i32, // index into results (outputs), else -1
	tie:          i32, // InOut: index into operands[] of the tied output; else -1
	view_of:      i32, // total_index of the source operand this is a width-view of, else -1
	view_bits:    i32, // the view width in bits, otherwise 0
	no_init:      bool,
	overwritten:  bool, // an input whose register the template writes, lowered as tied to a discarded output
}

// An Entity is a named "thing" in the language
Entity :: struct {
	kind:               EntityKind,
	global_graph_node:  i32, // 1 + the index of its node in the global groups' graph, 0 if it is none
	id:                 u64,
	flags:              u64,
	state:              EntityState,
	checking_thread:    Futex, // 1 + the index of the thread in `check_entity_decl` for it, else 0
	min_dep_count:      i32,
	token:              Token,
	scope:              ^Scope,
	type:               ^Type,
	identifier:         ^Ast, // Can be nullptr
	interned_name:      InternedString,
	interned_name_hash: u32,
	decl_info:          ^DeclInfo,
	parent_proc_decl:   ^DeclInfo, // nullptr if in file/global scope
	file:               ^AstFile,
	pkg:                ^AstPackage,

	// TODO(bill): Cleanup how `using` works for entities
	using_parent:       ^Entity,
	using_expr:         ^Ast,
	aliased_of:         ^Entity,
	code_gen_module:    ^lbModule,
	code_gen_procedure: ^lbProcedure,
	ir_mangled_name:    ^string, // the backend's name for it, published once as modules may name it in parallel
	order_in_src:       u64,
	deprecated_message: string,
	warning_message:    string,

	// IMPORTANT NOTE(bill): This must be a discriminated union because of patching
	// later entity kinds
	using _:            struct #raw_union {
		Dummy:       struct {
			start: u8,
		},
		Constant:    struct {
			value:             ExactValue,
			param_value:       ParameterValue,
			flags:             u32,
			field_group_index: i32,
			docs:              ^CommentGroup,
			comment:           ^CommentGroup,
			init_expr:         ^Ast, // only used for enum values
		},
		Variable:    struct {
			type_expr:             ^Ast, // only used for some variables within procedure bodies
			init_expr:             ^Ast, // only used for some variables within procedure bodies
			field_index:           i32,
			field_group_index:     i32,
			bit_field_bit_size:    u8,
			param_value:           ParameterValue,
			for_loop_parent_type:  ^Type,
			thread_local_model:    string,
			foreign_library:       ^Entity,
			foreign_library_ident: ^Ast,
			link_name:             string,
			link_prefix:           string,
			link_suffix:           string,
			link_section:          string,
			custom_align:          i64,
			docs:                  ^CommentGroup,
			comment:               ^CommentGroup,
			is_foreign:            bool,
			is_export:             bool,
			is_global:             bool,
			is_rodata:             bool,
		},
		TypeName:    struct {
			type_parameter_specialization: ^Type,
			original_type_for_parapoly:    ^Type,
			is_type_alias:                 bool,
			objc_is_implementation:        bool,
			objc_superclass:               ^Type,
			objc_ivar:                     ^Type,
			objc_context_provider:         ^Entity,
			objc_class_name:               string,
			objc_metadata:                 ^TypeNameObjCMetadata,
		},
		Procedure:   struct {
			tags:                  u64,
			foreign_library:       ^Entity,
			foreign_library_ident: ^Ast,
			link_name:             string,
			link_prefix:           string,
			link_suffix:           string,
			link_section:          string,
			objc_selector_name:    string,
			objc_class:            ^Entity,
			deferred_procedure:    DeferredProcedure,
			gen_procs:             ^GenProcsData,
			gen_procs_mutex:       BlockingMutex,
			optimization_mode:     ProcedureOptimizationMode,
			futex:                 ProcedureFutex,
			futex_parameter:       i32, // the index of what `futex` waits on or wakes
			synchronizes:          u8, // OdinAtomicMemoryOrder, see `@(synchronizes=...)`
			synchronizes_shared:   bool, // see `@(synchronizes_shared=...)`
			fast_math_flags:       u64,
			using _:               bit_field u16 {
				is_foreign:                 bool | 1,
				is_export:                  bool | 1,
				generated_from_polymorphic: bool | 1,
				entry_point_only:           bool | 1,
				has_instrumentation:        bool | 1,
				is_memcpy_like:             bool | 1,
				uses_branch_location:       bool | 1,
				is_anonymous:               bool | 1,
				no_sanitize_address:        bool | 1,
				no_sanitize_memory:         bool | 1,
				no_sanitize_thread:         bool | 1,
				is_objc_impl_or_import:     bool | 1,
				is_objc_class_method:       bool | 1,
			},
		},
		ProcGroup:   struct {
			is_asm_group: bool,
			entities:     [dynamic]^Entity,
		},
		Builtin:     struct {
			id: i32,
		},
		ImportName:  struct {
			path:  string,
			name:  string,
			scope: ^Scope,
		},
		LibraryName: struct {
			decl:               ^Ast,
			paths:              []string,
			name:               string,
			priority_index:     i64,
			ignore_duplicates:  bool,
			extra_linker_flags: string,
		},
		Nil:         i32,
		Label:       struct {
			name:            string,
			node:            ^Ast,
			parent:          ^Ast,
			asm_block_index: i32,
		},
		AsmTemplate: struct {
			node:                       ^Ast,
			proc_type:                  ^Type, // of its signature, as an asm group can make the entity's type invalid before its body is checked
			is_volatile:                bool,
			is_align_stack:             bool,
			is_pure:                    bool,
			has_observable_side_effect: bool,
			param_scope:                ^Scope,
			label_scope:                ^Scope,
			decls:                      [dynamic]AsmTemplateEntityDecl,
			clobber_registers_set:      StringSet,
			preserve_registers_set:     StringSet,
			clobber_flags:              bool,
			clobber_memory:             bool,
		},
	},
}

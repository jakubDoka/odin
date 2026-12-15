package checker

// NOTE(Jeroen): Minimum alignment for #load(file, <type>) slices
MINIMUM_SLICE_ALIGNMENT :: 16

BasicFlag :: u32

BasicFlag_Boolean :: 1 << 0
BasicFlag_Integer :: 1 << 1
BasicFlag_Unsigned :: 1 << 2
BasicFlag_Float :: 1 << 3
BasicFlag_Complex :: 1 << 4
BasicFlag_Quaternion :: 1 << 5
BasicFlag_Pointer :: 1 << 6
BasicFlag_String :: 1 << 7
BasicFlag_Rune :: 1 << 8
BasicFlag_Untyped :: 1 << 9

BasicFlag_LLVM :: 1 << 11

BasicFlag_EndianLittle :: 1 << 13
BasicFlag_EndianBig :: 1 << 14

BasicFlag_Numeric ::
	BasicFlag_Integer |
	BasicFlag_Float |
	BasicFlag_Complex |
	BasicFlag_Quaternion
BasicFlag_Ordered ::
	BasicFlag_Integer |
	BasicFlag_Float |
	BasicFlag_String |
	BasicFlag_Pointer |
	BasicFlag_Rune
BasicFlag_OrderedNumeric ::
	BasicFlag_Integer | BasicFlag_Float | BasicFlag_Rune
BasicFlag_ConstantType ::
	BasicFlag_Boolean |
	BasicFlag_Numeric |
	BasicFlag_String |
	BasicFlag_Pointer |
	BasicFlag_Rune
BasicFlag_SimpleCompare ::
	BasicFlag_Boolean | BasicFlag_Integer | BasicFlag_Pointer | BasicFlag_Rune

BasicType :: struct {
	kind:  BasicKind,
	flags: u32,
	size:  i64, // -1 if arch. dep.
	name:  string,
}

StructSoaKind :: enum u8 {
	StructSoa_None                 = 0,
	StructSoa_Fixed                = 1,
	StructSoa_Slice                = 2,
	StructSoa_Dynamic              = 3,
	StructSoa_FixedCapacityDynamic = 4, // `#soa[dynamic; N]T`
}

StructSoa_None :: StructSoaKind.StructSoa_None
StructSoa_Fixed :: StructSoaKind.StructSoa_Fixed
StructSoa_Slice :: StructSoaKind.StructSoa_Slice
StructSoa_Dynamic :: StructSoaKind.StructSoa_Dynamic
StructSoa_FixedCapacityDynamic :: StructSoaKind.StructSoa_FixedCapacityDynamic

TypeStruct :: struct {
	fields:                      []^Entity,
	tags:                        [^]string, // count == fields.count
	offsets:                     [^]i64, // count == fields.count
	node:                        ^Ast,
	scope:                       ^Scope,
	custom_align:                i64,
	custom_min_field_align:      i64,
	custom_max_field_align:      i64,
	polymorphic_params:          ^Type, // Type_Tuple
	polymorphic_parent:          ^Type,
	polymorphic_wait_signal:     Wait_Signal,
	soa_elem:                    ^Type,
	soa_generic_count:           ^Type, // `$N` in `#soa[$N]T`
	soa_count:                   i32,
	soa_kind:                    StructSoaKind,
	fields_wait_signal:          Wait_Signal,
	checking_thread:             Futex, // 1 + the index of the thread in `check_struct_type` for it, else 0
	soa_mutex:                   BlockingMutex,
	offset_mutex:                BlockingMutex, // for settings offsets
	is_polymorphic:              bool,
	using _:                     bit_field u8 {
		are_offsets_set:     bool | 1,
		is_packed:           bool | 1,
		is_raw_union:        bool | 1,
		is_all_or_none:      bool | 1,
		is_simple:           bool | 1,
		is_poly_specialized: bool | 1,
	},
	are_offsets_being_processed: bool,
	has_errors:                  bool, // final once `fields_wait_signal` is set
}

TypeUnion :: struct {
	variants:                []^Type,
	node:                    ^Ast,
	scope:                   ^Scope,
	variant_block_size:      i64,
	custom_align:            i64,
	polymorphic_params:      ^Type, // Type_Tuple
	polymorphic_parent:      ^Type,
	polymorphic_wait_signal: Wait_Signal,
	variants_wait_signal:    Wait_Signal, // signalled once `variants` is populated (mirrors TypeStruct.fields_wait_signal)
	checking_thread:         Futex, // 1 + the index of the thread in `check_union_type` for it, else 0
	tag_size:                i16,
	is_polymorphic:          bool,
	is_poly_specialized:     bool,
	kind:                    UnionTypeKind,
	constantable:            u8, // 0 unknown, 1 false, 2 true
	has_errors:              bool, // final once `variants_wait_signal` is set
}

TypeProc :: struct {
	node:                   ^Ast,
	scope:                  ^Scope,
	params:                 ^Type, // Type_Tuple
	results:                ^Type, // Type_Tuple
	param_count:            i32,
	result_count:           i32,
	specialization_count:   int,
	calling_convention:     ProcCallingConvention,
	variadic_index:         i32,
	require_target_feature: string,
	enable_target_feature:  string,
	// TODO(bill): Make this a flag set rather than bools
	variadic:               bool,
	require_results:        bool,
	c_vararg:               bool,
	is_polymorphic:         bool,
	is_poly_specialized:    bool,
	has_named_results:      bool,
	diverging:              bool, // no return
	return_by_pointer:      bool,
	optional_ok:            bool,
}

TypeNamed :: struct {
	name:                 string,
	base:                 ^Type,
	type_name:            ^Entity, /* Entity_TypeName */
	gen_types_data_mutex: BlockingMutex,
	gen_types_data:       ^GenTypesData,
}

TypeBasic :: BasicType

TypeGeneric :: struct {
	id:            i64,
	name:          string,
	interned_name: InternedString,
	specialized:   ^Type,
	scope:         ^Scope,
	entity:        ^Entity,
}

TypePointer :: struct {
	elem: ^Type,
}

TypeMultiPointer :: struct {
	elem: ^Type,
}

TypeArray :: struct {
	elem:          ^Type,
	count:         i64,
	generic_count: ^Type,
}

TypeEnumeratedArray :: struct {
	elem:      ^Type,
	index:     ^Type,
	min_value: ^ExactValue,
	max_value: ^ExactValue,
	count:     i64,
	op:        TokenKind,
	is_sparse: bool,
}

TypeSlice :: struct {
	elem: ^Type,
}

TypeDynamicArray :: struct {
	elem: ^Type,
}

TypeFixedCapacityDynamicArray :: struct {
	capacity:         i64,
	generic_capacity: ^Type,
	elem:             ^Type,
	padding_needed:   i64, /*-1 if unknown*/
}

TypeMap :: struct {
	key:                 ^Type,
	value:               ^Type,
	lookup_result_type:  ^Type,
	debug_metadata_type: ^Type,
}

TypeEnum :: struct {
	fields:          [dynamic]^Entity,
	node:            ^Ast,
	scope:           ^Scope,
	base_type:       ^Type,
	min_value:       ^ExactValue,
	max_value:       ^ExactValue,
	min_value_index: int,
	max_value_index: int,
}

TypeTuple :: struct {
	variables:                   []^Entity, /* Entity_Variable */
	offsets:                     [^]i64,
	mutex:                       BlockingMutex, /* for settings offsets */
	are_offsets_being_processed: bool,
	are_offsets_set:             bool,
	is_packed:                   bool,
}

TypeBitSet :: struct {
	elem:       ^Type,
	underlying: ^Type,
	lower:      i64,
	upper:      i64,
	node:       ^Ast,
}

TypeSimdVector :: struct {
	count:         i64,
	elem:          ^Type,
	generic_count: ^Type,
}

TypeMatrix :: struct {
	elem:                 ^Type,
	row_count:            i64,
	column_count:         i64,
	generic_row_count:    ^Type,
	generic_column_count: ^Type,
	stride_in_bytes:      i64,
	is_row_major:         bool,
}

TypeBitField :: struct {
	scope:        ^Scope,
	backing_type: ^Type,
	fields:       []^Entity,
	tags:         [^]string, /*count == fields.count*/
	bit_sizes:    []u8,
	bit_offsets:  []i64,
	node:         ^Ast,
}

TypeSoaPointer :: struct {
	elem: ^Type,
}

TypeFlag :: u32

TypeFlag_Polymorphic :: 1 << 1
TypeFlag_PolySpecialized :: 1 << 2
TypeFlag_InMinDepTypeInfoSet :: 1 << 3

Type :: struct {
	kind:           TypeKind,
	failure:        bool,
	flags:          u32, // TypeFlag
	cached_size:    i64,
	cached_align:   i64,
	canonical_hash: u64,
	cached_pointer: ^Type,
	using _:        struct #raw_union {
		Basic:                     TypeBasic,
		Named:                     TypeNamed,
		Generic:                   TypeGeneric,
		Pointer:                   TypePointer,
		MultiPointer:              TypeMultiPointer,
		Array:                     TypeArray,
		EnumeratedArray:           TypeEnumeratedArray,
		Slice:                     TypeSlice,
		DynamicArray:              TypeDynamicArray,
		FixedCapacityDynamicArray: TypeFixedCapacityDynamicArray,
		Map:                       TypeMap,
		Struct:                    TypeStruct,
		Union:                     TypeUnion,
		Enum:                      TypeEnum,
		Tuple:                     TypeTuple,
		Proc:                      TypeProc,
		BitSet:                    TypeBitSet,
		SimdVector:                TypeSimdVector,
		Matrix:                    TypeMatrix,
		BitField:                  TypeBitField,
		SoaPointer:                TypeSoaPointer,
	},
}

// IMPORTANT NOTE(bill): This must match the same as the in core.odin
Typeid_Kind :: enum u8 {
	Typeid_Invalid,
	Typeid_Integer,
	Typeid_Rune,
	Typeid_Float,
	Typeid_Complex,
	Typeid_Quaternion,
	Typeid_String,
	Typeid_Boolean,
	Typeid_Any,
	Typeid_Type_Id,
	Typeid_Pointer,
	Typeid_Multi_Pointer,
	Typeid_Procedure,
	Typeid_Array,
	Typeid_Enumerated_Array,
	Typeid_Dynamic_Array,
	Typeid_Slice,
	Typeid_Tuple,
	Typeid_Struct,
	Typeid_Union,
	Typeid_Enum,
	Typeid_Map,
	Typeid_Bit_Set,
	Typeid_Simd_Vector,
	Typeid_Matrix,
	Typeid_SoaPointer,
	Typeid_Bit_Field,
	Typeid_Fixed_Capacity_Dynamic_Array,
	Typeid__COUNT,
}

Typeid_Invalid :: Typeid_Kind.Typeid_Invalid
Typeid_Integer :: Typeid_Kind.Typeid_Integer
Typeid_Rune :: Typeid_Kind.Typeid_Rune
Typeid_Float :: Typeid_Kind.Typeid_Float
Typeid_Complex :: Typeid_Kind.Typeid_Complex
Typeid_Quaternion :: Typeid_Kind.Typeid_Quaternion
Typeid_String :: Typeid_Kind.Typeid_String
Typeid_Boolean :: Typeid_Kind.Typeid_Boolean
Typeid_Any :: Typeid_Kind.Typeid_Any
Typeid_Type_Id :: Typeid_Kind.Typeid_Type_Id
Typeid_Pointer :: Typeid_Kind.Typeid_Pointer
Typeid_Multi_Pointer :: Typeid_Kind.Typeid_Multi_Pointer
Typeid_Procedure :: Typeid_Kind.Typeid_Procedure
Typeid_Array :: Typeid_Kind.Typeid_Array
Typeid_Enumerated_Array :: Typeid_Kind.Typeid_Enumerated_Array
Typeid_Dynamic_Array :: Typeid_Kind.Typeid_Dynamic_Array
Typeid_Slice :: Typeid_Kind.Typeid_Slice
Typeid_Tuple :: Typeid_Kind.Typeid_Tuple
Typeid_Struct :: Typeid_Kind.Typeid_Struct
Typeid_Union :: Typeid_Kind.Typeid_Union
Typeid_Enum :: Typeid_Kind.Typeid_Enum
Typeid_Map :: Typeid_Kind.Typeid_Map
Typeid_Bit_Set :: Typeid_Kind.Typeid_Bit_Set
Typeid_Simd_Vector :: Typeid_Kind.Typeid_Simd_Vector
Typeid_Matrix :: Typeid_Kind.Typeid_Matrix
Typeid_SoaPointer :: Typeid_Kind.Typeid_SoaPointer
Typeid_Bit_Field :: Typeid_Kind.Typeid_Bit_Field
Typeid_Fixed_Capacity_Dynamic_Array ::
	Typeid_Kind.Typeid_Fixed_Capacity_Dynamic_Array
Typeid__COUNT :: Typeid_Kind.Typeid__COUNT

// IMPORTANT NOTE(bill): This must match the same as the in core.odin
TypeInfoFlag :: u32

TypeInfoFlag_Comparable :: 1 << 0
TypeInfoFlag_Simple_Compare :: 1 << 1

MATRIX_ELEMENT_COUNT_MIN :: 1
MATRIX_ELEMENT_COUNT_MAX :: 64
MATRIX_ELEMENT_MAX_SIZE :: MATRIX_ELEMENT_COUNT_MAX * (2 * 8) // complex128

SIMD_ELEMENT_COUNT_MIN :: 1
SIMD_ELEMENT_COUNT_MAX :: 64

// TODO(bill): Should I add extra information here specifying the kind of selection?
// e.g. field, constant, array field, type field, etc.
Selection :: struct {
	entity:          ^Entity,
	index:           [dynamic]i32,
	indirect:        bool, // Set if there was a pointer deref anywhere down the line
	swizzle_count:   u8, // maximum components = 4
	swizzle_indices: u8, // 2 bits per component, representing which swizzle index
	is_bit_field:    bool,
	pseudo_field:    bool,
}

OdinAtomicMemoryOrder :: enum i32 {
	OdinAtomicMemoryOrder_relaxed = 0, // unordered
	OdinAtomicMemoryOrder_consume = 1, // monotonic
	OdinAtomicMemoryOrder_acquire = 2,
	OdinAtomicMemoryOrder_release = 3,
	OdinAtomicMemoryOrder_acq_rel = 4,
	OdinAtomicMemoryOrder_seq_cst = 5,
	OdinAtomicMemoryOrder_COUNT,
}

OdinAtomicMemoryOrder_relaxed ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_relaxed
OdinAtomicMemoryOrder_consume ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_consume
OdinAtomicMemoryOrder_acquire ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_acquire
OdinAtomicMemoryOrder_release ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_release
OdinAtomicMemoryOrder_acq_rel ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_acq_rel
OdinAtomicMemoryOrder_seq_cst ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_seq_cst
OdinAtomicMemoryOrder_COUNT ::
	OdinAtomicMemoryOrder.OdinAtomicMemoryOrder_COUNT

OdinFutexOperation :: enum i32 {
	OdinFutexOperation_Wait = 0,
	OdinFutexOperation_Wake = 1,
	OdinFutexOperation_COUNT,
}

OdinFutexOperation_Wait :: OdinFutexOperation.OdinFutexOperation_Wait
OdinFutexOperation_Wake :: OdinFutexOperation.OdinFutexOperation_Wake
OdinFutexOperation_COUNT :: OdinFutexOperation.OdinFutexOperation_COUNT

OdinFastMathFlag :: enum u8 {
	OdinFastMath_Allow_Reassoc = 0,
	OdinFastMath_No_NaNs = 1,
	OdinFastMath_No_Infs = 2,
	OdinFastMath_No_Signed_Zeros = 3,
	OdinFastMath_Allow_Reciprocal = 4,
	OdinFastMath_Allow_Contract = 5,
	OdinFastMath_Approx_Func = 6,
	OdinFastMath_COUNT,
}

OdinFastMath_Allow_Reassoc :: OdinFastMathFlag.OdinFastMath_Allow_Reassoc
OdinFastMath_No_NaNs :: OdinFastMathFlag.OdinFastMath_No_NaNs
OdinFastMath_No_Infs :: OdinFastMathFlag.OdinFastMath_No_Infs
OdinFastMath_No_Signed_Zeros :: OdinFastMathFlag.OdinFastMath_No_Signed_Zeros
OdinFastMath_Allow_Reciprocal :: OdinFastMathFlag.OdinFastMath_Allow_Reciprocal
OdinFastMath_Allow_Contract :: OdinFastMathFlag.OdinFastMath_Allow_Contract
OdinFastMath_Approx_Func :: OdinFastMathFlag.OdinFastMath_Approx_Func
OdinFastMath_COUNT :: OdinFastMathFlag.OdinFastMath_COUNT

// IMPORTANT TODO(bill): SHould this TypePath code be removed since type cycle checking is handled much earlier on?
TypePath :: struct {
	mutex:   RecursiveMutex,
	path:    [dynamic]^Entity, // Entity_TypeName;
	failure: bool,
}

TypeEndianKind :: enum i32 {
	TypeEndian_Platform,
	TypeEndian_Little,
	TypeEndian_Big,
}

TypeEndian_Platform :: TypeEndianKind.TypeEndian_Platform
TypeEndian_Little :: TypeEndianKind.TypeEndian_Little
TypeEndian_Big :: TypeEndianKind.TypeEndian_Big

ProcTypeOverloadKind :: enum i32 {
	ProcOverload_Identical, // The types are identical
	ProcOverload_CallingConvention,
	ProcOverload_ParamCount,
	ProcOverload_ParamVariadic,
	ProcOverload_ParamTypes,
	ProcOverload_ParamConstant,
	ProcOverload_ResultCount,
	ProcOverload_ResultTypes,
	ProcOverload_Polymorphic,
	ProcOverload_TargetFeatures,
	ProcOverload_NotProcedure,
}

ProcOverload_Identical :: ProcTypeOverloadKind.ProcOverload_Identical
ProcOverload_CallingConvention ::
	ProcTypeOverloadKind.ProcOverload_CallingConvention
ProcOverload_ParamCount :: ProcTypeOverloadKind.ProcOverload_ParamCount
ProcOverload_ParamVariadic :: ProcTypeOverloadKind.ProcOverload_ParamVariadic
ProcOverload_ParamTypes :: ProcTypeOverloadKind.ProcOverload_ParamTypes
ProcOverload_ParamConstant :: ProcTypeOverloadKind.ProcOverload_ParamConstant
ProcOverload_ResultCount :: ProcTypeOverloadKind.ProcOverload_ResultCount
ProcOverload_ResultTypes :: ProcTypeOverloadKind.ProcOverload_ResultTypes
ProcOverload_Polymorphic :: ProcTypeOverloadKind.ProcOverload_Polymorphic
ProcOverload_TargetFeatures :: ProcTypeOverloadKind.ProcOverload_TargetFeatures
ProcOverload_NotProcedure :: ProcTypeOverloadKind.ProcOverload_NotProcedure

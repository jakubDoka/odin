package backend

import "../checker"
import "core:fmt"
import "core:sync"

lb_type_info_record_type :: proc(t: ^Type) -> ^Type {
	switch t.kind {
	case .Type_Named:
		return checker.t_type_info_named
	case .Type_Basic:
		if checker.is_type_untyped(t) do return nil
		if checker.is_type_boolean(t) do return checker.t_type_info_boolean
		if t.Basic.kind == .Basic_rune do return checker.t_type_info_rune
		if checker.is_type_integer(t) do return checker.t_type_info_integer
		if checker.is_type_float(t) do return checker.t_type_info_float
		if checker.is_type_complex(t) do return checker.t_type_info_complex
		if checker.is_type_quaternion(t) do return checker.t_type_info_quaternion
		#partial switch t.Basic.kind {
		case .Basic_rawptr:
			return checker.t_type_info_pointer
		case .Basic_string, .Basic_string16, .Basic_cstring, .Basic_cstring16:
			return checker.t_type_info_string
		case .Basic_any:
			return checker.t_type_info_any
		case .Basic_typeid:
			return checker.t_type_info_typeid
		}
	case .Type_Pointer:
		return checker.t_type_info_pointer
	case .Type_MultiPointer:
		return checker.t_type_info_multi_pointer
	case .Type_SoaPointer:
		return checker.t_type_info_soa_pointer
	case .Type_Array:
		return checker.t_type_info_array
	case .Type_EnumeratedArray:
		return checker.t_type_info_enumerated_array
	case .Type_DynamicArray:
		return checker.t_type_info_dynamic_array
	case .Type_FixedCapacityDynamicArray:
		return checker.t_type_info_fixed_capacity_dynamic_array
	case .Type_Slice:
		return checker.t_type_info_slice
	case .Type_Proc:
		return checker.t_type_info_procedure
	case .Type_Tuple:
		return checker.t_type_info_parameters
	case .Type_Enum:
		return checker.t_type_info_enum
	case .Type_Union:
		return checker.t_type_info_union
	case .Type_Struct:
		return checker.t_type_info_struct
	case .Type_Map:
		return checker.t_type_info_map
	case .Type_BitSet:
		return checker.t_type_info_bit_set
	case .Type_SimdVector:
		return checker.t_type_info_simd_vector
	case .Type_Matrix:
		return checker.t_type_info_matrix
	case .Type_BitField:
		return checker.t_type_info_bit_field
	case .Type_Invalid, .Type_Generic, .Type_Count:
	}
	return nil
}

// B5: E6 data emission and procedure-local constants use the same typeid bits.
lb_typeid :: proc(type: ^Type) -> u64 {
	assert(!checker.build_context.no_rtti)
	bits := checker.type_hash_canonical_type(checker.default_type(type))
	assert(bits != 0)
	return bits
}

// B5: resolve the address through the E6 type-info table.
lb_type_info :: proc(p: ^lbProcedure, type: ^Type) -> lbValue {
	assert(!checker.build_context.no_rtti)
	i := checker.type_info_index(p.module.info, type, true)
	table, found := lb_lookup_member(p.module, LB_TYPE_INFO_DATA_NAME)
	assert(found && i >= 0)
	ptr := lb_emit_symbol_addend(
		p,
		table,
		i64(i) * 8,
		checker.alloc_type_pointer(checker.t_type_info_ptr),
	)
	return lb_emit_load_ptr(p, ptr)
}

lb_type_info_has_tags :: proc(t: ^Type) -> bool {
	tags: []string
	#partial switch t.kind {
	case .Type_Struct:
		if t.Struct.tags != nil do tags = t.Struct.tags[:len(t.Struct.fields)]
	case .Type_BitField:
		if t.BitField.tags != nil do tags = t.BitField.tags[:len(t.BitField.fields)]
	}
	for tag in tags {
		if tag != "" do return true
	}
	return false
}

lb_type_info_field_flags :: proc(f: ^checker.Entity) -> u8 {
	flags: u8
	if sync.atomic_load(&f.flags) & checker.EntityFlag_Using != 0 do flags |= 1 << 0 // .Using
	if sync.atomic_load(&f.flags) & checker.EntityFlag_Subtype != 0 do flags |= 1 << 1 // .Subtype
	if sync.atomic_load(&f.flags) & checker.EntityFlag_SoaSplit != 0 do flags |= 1 << 2 // .Soa_Split
	return flags
}

lb_type_info_struct_has_field_flags :: proc(t: ^Type) -> bool {
	assert(t.kind == .Type_Struct)
	for f in t.Struct.fields {
		if lb_type_info_field_flags(f) != 0 do return true
	}
	return false
}

lb_type_info_enum_values_are_indices :: proc(t: ^Type) -> bool {
	assert(t.kind == .Type_Enum)
	for f, i in t.Enum.fields {
		if checker.exact_value_to_i64(f.Constant.value) != i64(i) do return false
	}
	return true
}

// B5: emit type-info records, their referenced data, and the runtime type_table.
lb_setup_type_info_data :: proc(m: ^lbModule) { 	// NOTE(bill): Setup type_info data
	if checker.build_context.no_rtti do return
	context.allocator = m.allocator
	types := m.info.type_info_types_hash_map[:]
	count := len(types)
	_, found := lb_lookup_member(m, LB_TYPE_INFO_DATA_NAME)
	assert(count > 0 && !found)
	table_type := checker.alloc_type_array(checker.t_type_info_ptr, i64(count))
	table := lb_data_declare(m, table_type, LB_TYPE_INFO_DATA_NAME)
	lb_add_member(m, LB_TYPE_INFO_DATA_NAME, table)

	records := make([]lbSymbol, count)
	records[0] = lb_data_declare(m, checker.t_type_info, "__$ti-0")
	for tt in types {
		if tt.type == nil || tt.type == checker.t_invalid do continue
		index := checker.type_info_index(m.info, tt, false)
		if index <= 0 || records[index].type != nil do continue
		rec := lb_type_info_record_type(tt.type)
		if rec == nil do rec = checker.t_type_info
		records[index] = lb_data_declare(m, rec, fmt.aprintf("__$ti-%d", index))
	}

	handled := make([]bool, count)
	for tt in types {
		if tt.type == nil || tt.type == checker.t_invalid do continue
		index := checker.type_info_index(m.info, tt, false)
		if index <= 0 || handled[index] do continue
		handled[index] = true
		lb_write_type_info_record(m, records, index, tt.type)
	}

	image := lb_data_image(m, table_type)
	for symbol, index in records {
		if symbol.type != nil do lb_data_write_reloc(&image, 8 * index, symbol)
	}
	lb_data_set_image(m, table, image)

	e := checker.scope_lookup_current(
		m.info.runtime_package.scope,
		checker.string_interner_insert("type_table"),
	)
	assert(e != nil)
	symbol := checker.map_get(&m.values, e)
	assert(
		symbol != nil &&
		symbol.kind == .Data &&
		checker.is_type_slice(symbol.type),
	)
	runtime_table := lb_data_image(m, symbol.type)
	lb_data_write_reloc(&runtime_table, 0, table)
	lb_data_write_bits(&runtime_table, 8, 8, u128(count))
	lb_data_set_image(m, symbol^, runtime_table)
}

lbTypeInfoRecord :: struct {
	m:       ^lbModule,
	records: []lbSymbol,
	type:    ^Type,
	image:   lbDataImage,
}

lb_rtti_symbol :: proc(rec: ^lbTypeInfoRecord, type: ^Type) -> lbSymbol {
	index := checker.type_info_index(rec.m.info, type, true)
	assert(index >= 0 && rec.records[index].type != nil)
	return rec.records[index]
}

lb_rtti_bits :: proc(rec: ^lbTypeInfoRecord, index: i64, bits: i64) {
	type: ^Type
	offset := checker.type_offset_of(rec.type, index, &type)
	lb_data_write_bits(
		&rec.image,
		int(offset),
		int(checker.type_size_of(type)),
		u128(u64(bits)),
	)
}

lb_rtti_link :: proc(
	rec: ^lbTypeInfoRecord,
	index: i64,
	symbol: lbSymbol,
	slice_count: int = -1,
) {
	offset := int(checker.type_offset_of(rec.type, index))
	lb_data_write_reloc(&rec.image, offset, symbol)
	if slice_count >= 0 do lb_data_write_bits(&rec.image, offset + 8, 8, u128(slice_count))
}

lb_rtti_type :: proc(rec: ^lbTypeInfoRecord, index: i64, type: ^Type) {
	if type != nil do lb_rtti_link(rec, index, lb_rtti_symbol(rec, type))
}

lb_rtti_string :: proc(rec: ^lbTypeInfoRecord, index: i64, text: string) {
	lb_data_write_string(
		rec.m,
		&rec.image,
		int(checker.type_offset_of(rec.type, index)),
		transmute([]u8)text,
		checker.t_u8,
		false,
	)
}

lb_write_type_info_record :: proc(
	m: ^lbModule,
	records: []lbSymbol,
	index: int,
	t: ^Type,
) {
	symbol := records[index]
	rec := lbTypeInfoRecord {
		m       = m,
		records = records,
		type    = checker.t_type_info,
		image   = lb_data_image(m, symbol.type),
	}
	lb_rtti_bits(&rec, 0, checker.type_size_of(t))
	lb_rtti_bits(&rec, 1, checker.type_align_of(t))
	lb_rtti_bits(&rec, 2, i64(checker.type_info_flags_of_type(t)))
	lb_rtti_bits(&rec, 3, i64(lb_typeid(t)))
	if symbol.type == checker.t_type_info {
		lb_data_set_image(m, symbol, rec.image)
		return
	}

	variant := checker.t_type_info_variant
	tag_size := checker.union_tag_size(variant)
	tag_offset :=
		(sync.atomic_load(&variant.Union.variant_block_size) + tag_size - 1) &~ (tag_size - 1)
	variant_offset := checker.type_offset_of(rec.type, 4)
	tag := checker.union_variant_index_checked(
		variant,
		checker.alloc_type_pointer(symbol.type),
	)
	assert(tag > 0)
	lb_rtti_link(&rec, 4, symbol)
	lb_data_write_bits(
		&rec.image,
		int(variant_offset + tag_offset),
		int(tag_size),
		u128(tag),
	)
	rec.type = symbol.type
	assert(checker.type_offset_of(rec.type, 0) == 0)

	#partial switch t.kind {
	case .Type_Named:
		e := t.Named.type_name
		lb_rtti_string(&rec, 1, e.token.string)
		lb_rtti_type(&rec, 2, t.Named.base)
		if e.pkg != nil do lb_rtti_string(&rec, 3, e.pkg.name)
		proc_name: string
		if d := sync.atomic_load(&e.parent_proc_decl);
		   d != nil && sync.atomic_load(&d.entity) != nil && sync.atomic_load(&d.entity).kind == .Entity_Procedure {
			proc_name = sync.atomic_load(&d.entity).token.string
		}
		loc := lb_const_source_code_location_as_global_ptr(
			m,
			proc_name,
			e.token.pos,
		)
		lb_data_copy_image(
			&rec.image,
			int(checker.type_offset_of(rec.type, 4)),
			loc.static_value.image,
		)
	case .Type_Basic:
		endian := i64(0)
		if t.Basic.flags & checker.BasicFlag_EndianLittle != 0 do endian = 1
		if t.Basic.flags & checker.BasicFlag_EndianBig != 0 do endian = 2
		switch rec.type {
		case checker.t_type_info_integer:
			lb_rtti_bits(
				&rec,
				1,
				i64(t.Basic.flags & checker.BasicFlag_Unsigned == 0),
			)
			lb_rtti_bits(&rec, 2, endian)
		case checker.t_type_info_float:
			lb_rtti_bits(&rec, 1, endian)
		case checker.t_type_info_string:
			lb_rtti_bits(
				&rec,
				1,
				i64(checker.is_type_cstring(t) || checker.is_type_cstring16(t)),
			)
			lb_rtti_bits(
				&rec,
				2,
				i64(
					t.Basic.kind == .Basic_string16 || t.Basic.kind == .Basic_cstring16,
				),
			)
		}
	case .Type_Pointer:
		lb_rtti_type(&rec, 1, t.Pointer.elem)
	case .Type_MultiPointer:
		lb_rtti_type(&rec, 1, t.MultiPointer.elem)
	case .Type_SoaPointer:
		lb_rtti_type(&rec, 1, t.SoaPointer.elem)
	case .Type_Array:
		lb_rtti_type(&rec, 1, t.Array.elem)
		lb_rtti_bits(&rec, 2, checker.type_size_of(t.Array.elem))
		lb_rtti_bits(&rec, 3, t.Array.count)
	case .Type_EnumeratedArray:
		lb_rtti_type(&rec, 1, t.EnumeratedArray.elem)
		lb_rtti_type(&rec, 2, t.EnumeratedArray.index)
		lb_rtti_bits(&rec, 3, checker.type_size_of(t.EnumeratedArray.elem))
		lb_rtti_bits(&rec, 4, t.EnumeratedArray.count)
		lb_rtti_bits(
			&rec,
			5,
			checker.exact_value_to_i64(t.EnumeratedArray.min_value^),
		)
		lb_rtti_bits(
			&rec,
			6,
			checker.exact_value_to_i64(t.EnumeratedArray.max_value^),
		)
		lb_rtti_bits(&rec, 7, i64(t.EnumeratedArray.is_sparse))
	case .Type_DynamicArray:
		lb_rtti_type(&rec, 1, t.DynamicArray.elem)
		lb_rtti_bits(&rec, 2, checker.type_size_of(t.DynamicArray.elem))
	case .Type_FixedCapacityDynamicArray:
		lb_rtti_type(&rec, 1, t.FixedCapacityDynamicArray.elem)
		lb_rtti_bits(
			&rec,
			2,
			checker.type_size_of(t.FixedCapacityDynamicArray.elem),
		)
		lb_rtti_bits(&rec, 3, t.FixedCapacityDynamicArray.capacity)
		lb_rtti_bits(&rec, 4, checker.type_offset_of(t, 1))
	case .Type_Slice:
		lb_rtti_type(&rec, 1, t.Slice.elem)
		lb_rtti_bits(&rec, 2, checker.type_size_of(t.Slice.elem))
	case .Type_Proc:
		lb_rtti_type(&rec, 1, t.Proc.params)
		lb_rtti_type(&rec, 2, t.Proc.results)
		lb_rtti_bits(&rec, 3, i64(t.Proc.variadic))
		lb_rtti_bits(&rec, 4, i64(t.Proc.calling_convention))
	case .Type_Tuple, .Type_Enum, .Type_Struct, .Type_BitField:
		lb_write_type_info_fields(&rec, t)
	case .Type_Union:
		count := len(t.Union.variants)
		if count > 0 {
			array := checker.alloc_type_array(checker.t_type_info_ptr, i64(count))
			member := lb_data_declare(m, array)
			image := lb_data_image(m, array)
			for type, i in t.Union.variants do lb_data_write_reloc(&image, 8 * i, lb_rtti_symbol(&rec, type))
			lb_data_set_image(m, member, image)
			lb_rtti_link(&rec, 1, member, count)
		}
		if tag_size := checker.union_tag_size(t); tag_size > 0 {
			lb_rtti_bits(
				&rec,
				2,
				(sync.atomic_load(&t.Union.variant_block_size) + tag_size - 1) &~ (tag_size - 1),
			)
			lb_rtti_type(&rec, 3, checker.union_tag_type(t))
		}
		if checker.is_type_comparable(t) && !checker.is_type_simple_compare(t) {
			lb_rtti_link(&rec, 4, lb_equal_proc_for_type(m, t))
		}
		lb_rtti_bits(&rec, 5, i64(t.Union.custom_align != 0))
		lb_rtti_bits(&rec, 6, i64(t.Union.kind == .UnionType_no_nil))
		lb_rtti_bits(&rec, 7, i64(t.Union.kind == .UnionType_shared_nil))
	case .Type_Map:
		lb_rtti_type(&rec, 1, t.Map.key)
		lb_rtti_type(&rec, 2, t.Map.value)
		lb_rtti_link(&rec, 3, lb_gen_map_info_ptr(m, t))
	case .Type_BitSet:
		underlying := t.BitSet.underlying
		if underlying == nil do underlying = checker.bit_set_to_int(t)
		lb_rtti_type(&rec, 1, t.BitSet.elem)
		lb_rtti_type(&rec, 2, underlying)
		lb_rtti_bits(&rec, 3, i64(t.BitSet.underlying != nil))
		lb_rtti_bits(&rec, 4, t.BitSet.lower)
		lb_rtti_bits(&rec, 5, t.BitSet.upper)
	case .Type_SimdVector:
		lb_rtti_type(&rec, 1, t.SimdVector.elem)
		lb_rtti_bits(&rec, 2, checker.type_size_of(t.SimdVector.elem))
		lb_rtti_bits(&rec, 3, t.SimdVector.count)
	case .Type_Matrix:
		lb_rtti_type(&rec, 1, t.Matrix.elem)
		lb_rtti_bits(&rec, 2, checker.type_size_of(t.Matrix.elem))
		lb_rtti_bits(&rec, 3, checker.matrix_type_stride_in_elems(t))
		lb_rtti_bits(&rec, 4, t.Matrix.row_count)
		lb_rtti_bits(&rec, 5, t.Matrix.column_count)
		lb_rtti_bits(&rec, 6, i64(t.Matrix.is_row_major))
	}
	lb_data_set_image(m, symbol, rec.image)
}

lb_write_type_info_fields :: proc(rec: ^lbTypeInfoRecord, t: ^Type) {
	fields: []^checker.Entity
	tags: []string
	#partial switch t.kind {
	case .Type_Tuple:
		fields = t.Tuple.variables
	case .Type_Enum:
		fields = t.Enum.fields[:]
		lb_rtti_type(rec, 1, t.Enum.base_type)
	case .Type_Struct:
		fields = t.Struct.fields[:]
		if t.Struct.tags != nil do tags = t.Struct.tags[:len(fields)]
		flags: i64
		if t.Struct.is_packed do flags |= 1 << 0
		if t.Struct.is_raw_union do flags |= 1 << 1
		if t.Struct.is_all_or_none do flags |= 1 << 2
		if t.Struct.custom_align != 0 do flags |= 1 << 3
		lb_rtti_bits(rec, 7, flags)
		if t.Struct.soa_kind != .StructSoa_None {
			lb_rtti_bits(rec, 8, i64(t.Struct.soa_kind))
			lb_rtti_bits(rec, 9, i64(t.Struct.soa_count))
			lb_rtti_type(rec, 10, t.Struct.soa_elem)
		}
		if checker.is_type_comparable(t) && !checker.is_type_simple_compare(t) {
			lb_rtti_link(rec, 11, lb_equal_proc_for_type(rec.m, t))
		}
	case .Type_BitField:
		fields = t.BitField.fields[:]
		if t.BitField.tags != nil do tags = t.BitField.tags[:len(fields)]
		lb_rtti_type(rec, 1, t.BitField.backing_type)
	}
	count := len(fields)
	if count == 0 do return

	m := rec.m
	names := lb_data_image(
		m,
		checker.alloc_type_array(checker.t_string, i64(count)),
	)
	types := lb_data_image(
		m,
		checker.alloc_type_array(checker.t_type_info_ptr, i64(count)),
	)
	for f, i in fields {
		lb_data_write_string(
			m,
			&names,
			16 * i,
			transmute([]u8)f.token.string,
			checker.t_u8,
			false,
		)
		if t.kind != .Type_Enum do lb_data_write_reloc(&types, 8 * i, lb_rtti_symbol(rec, f.type))
	}
	names_symbol := finish(m, checker.t_string, count, names)
	if t.kind == .Type_Enum {
		values := lb_data_image(
			m,
			checker.alloc_type_array(checker.t_type_info_enum_value, i64(count)),
		)
		for f, i in fields do lb_data_write_bits(&values, 8 * i, 8, u128(u64(checker.exact_value_to_i64(f.Constant.value))))
		lb_rtti_link(rec, 2, names_symbol, count)
		lb_rtti_link(
			rec,
			3,
			finish(m, checker.t_type_info_enum_value, count, values),
			count,
		)
		return
	}
	types_symbol := finish(m, checker.t_type_info_ptr, count, types)
	if t.kind == .Type_Tuple {
		lb_rtti_link(rec, 1, types_symbol, count)
		lb_rtti_link(rec, 2, names_symbol, count)
		return
	}

	tag_image := lb_data_image(
		m,
		checker.alloc_type_array(checker.t_string, i64(count)),
	)
	for tag, i in tags do lb_data_write_string(m, &tag_image, 16 * i, transmute([]u8)tag, checker.t_u8, false)
	tags_symbol := finish(m, checker.t_string, count, tag_image)
	offsets := lb_data_image(
		m,
		checker.alloc_type_array(checker.t_uintptr, i64(count)),
	)
	if t.kind == .Type_Struct {
		flags := lb_data_image(
			m,
			checker.alloc_type_array(checker.t_u8, i64(count)),
		)
		for f, i in fields {
			offset :=
				checker.type_offset_of(t, i64(i)) if !t.Struct.is_raw_union else 0
			lb_data_write_bits(&offsets, 8 * i, 8, u128(offset))
			lb_data_write_bits(&flags, i, 1, u128(lb_type_info_field_flags(f)))
		}
		lb_rtti_link(rec, 1, types_symbol)
		lb_rtti_link(rec, 2, names_symbol)
		lb_rtti_link(rec, 3, finish(m, checker.t_uintptr, count, offsets))
		lb_rtti_link(rec, 4, finish(m, checker.t_u8, count, flags))
		lb_rtti_link(rec, 5, tags_symbol)
		lb_rtti_bits(rec, 6, i64(count))
	} else {
		sizes := lb_data_image(
			m,
			checker.alloc_type_array(checker.t_uintptr, i64(count)),
		)
		offset: u128
		for size, i in t.BitField.bit_sizes {
			lb_data_write_bits(&sizes, 8 * i, 8, u128(size))
			lb_data_write_bits(&offsets, 8 * i, 8, offset)
			offset += u128(size)
		}
		lb_rtti_link(rec, 2, names_symbol)
		lb_rtti_link(rec, 3, types_symbol)
		lb_rtti_link(rec, 4, finish(m, checker.t_uintptr, count, sizes))
		lb_rtti_link(rec, 5, finish(m, checker.t_uintptr, count, offsets))
		lb_rtti_link(rec, 6, tags_symbol)
		lb_rtti_bits(rec, 7, i64(count))
	}

	finish :: proc(
		m: ^lbModule,
		elem: ^Type,
		count: int,
		image: lbDataImage,
	) -> lbSymbol {
		symbol := lb_data_declare(m, checker.alloc_type_array(elem, i64(count)))
		lb_data_set_image(m, symbol, image)
		return symbol
	}
}

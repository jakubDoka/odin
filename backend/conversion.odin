package backend

import "../checker"
import "core:fmt"
import "core:strings"

lb_conv_aggregate :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type: ^Type,
) -> lbValue {
	src, dst := checker.core_type(value.type), checker.core_type(type)
	if checker.is_type_soa_of_array(dst, src) ||
	   checker.is_type_soa_of_array(src, dst) {
		return lb_emit_soa_array_conv(p, value, type)
	}

	if dst.kind == .Type_SimdVector && src.kind != .Type_SimdVector {
		elem := lb_emit_conv(p, value, dst.SimdVector.elem)
		if splat, ok := lb_emit_simd_splat(p, elem, type); ok do return splat
		result := lb_add_local_generated(p, type, false)
		ptr := lb_addr_get_ptr(p, result)
		for i in 0 ..< int(dst.SimdVector.count) {
			lane := lb_emit_array_epi(p, ptr, i)
			lb_emit_store(p, {node = lane.node, type = elem.type}, elem)
		}
		return {node = result.node, type = type, is_address = true}
	}
	if src.kind == .Type_SimdVector {
		return lb_emit_unsupported_value(p, .SIMD, {}, type, "vector conversion")
	}
	if dst.kind == .Type_Union {
		variant: ^Type
		for candidate in dst.Union.variants {
			if checker.are_types_identical(candidate, value.type) ||
			   (value.type == checker.t_llvm_bool &&
					   checker.is_type_boolean(candidate)) {
				variant = candidate
				break
			}
		}
		if variant == nil {
			for candidate in dst.Union.variants {
				if checker.internal_check_is_assignable_to(value.type, candidate) {
					assert(variant == nil)
					variant = candidate
				}
			}
		}
		assert(variant != nil)
		payload := lb_emit_conv(p, value, variant)
		addr := lb_add_local_generated(p, type, true)
		lb_emit_store_union_variant(p, lb_addr_get_ptr(p, addr), payload, variant)
		return lb_addr_load(p, addr)
	}

	if checker.is_type_any(dst) {
		source_type := checker.default_type(value.type)
		data: lbValue
		if original, ok := lb_load_address(p, value); ok {
			data = lb_addr_get_ptr(p, original)
		} else {
			data = lb_aligned_address_from_load_or_generate_local(p, value)
		}
		fields := [2]lbValue {
			lb_emit_conv(p, data, checker.t_rawptr),
			lb_const_int(p, checker.t_typeid, transmute(i64)lb_typeid(source_type)),
		}
		return lb_build_struct_value(p, type, &fields[0], len(fields))
	}

	if checker.is_type_cstring(src) && checker.is_type_string(dst) {
		args := [1]lbValue{value}
		return lb_emit_conv(
			p,
			lb_emit_runtime_call(p, "cstring_to_string", args[:]),
			type,
		)
	}
	if checker.is_type_cstring16(src) && checker.is_type_string16(dst) {
		args := [1]lbValue{value}
		return lb_emit_conv(
			p,
			lb_emit_runtime_call(p, "cstring16_to_string16", args[:]),
			type,
		)
	}
	if checker.is_type_string(src) && checker.is_type_cstring(dst) {
		str := lb_get_const_string(p.module, value)
		pointer := lb_materialize_static_value(
			p,
			lb_find_or_add_entity_string_ptr(p.module, str, false),
		)
		pointer.type = type
		return pointer
	}
	if (checker.is_type_u8_slice(src) && checker.is_type_string(dst)) ||
	   (checker.is_type_string(src) && checker.is_type_u8_slice(dst)) ||
	   (checker.is_type_u16_slice(src) && checker.is_type_string16(dst)) ||
	   (checker.is_type_string16(src) && checker.is_type_u16_slice(dst)) {
		return lb_emit_transmute(p, value, type)
	}

	if checker.is_type_complex(dst) || checker.is_type_quaternion(dst) {
		elem := checker.base_complex_elem_type(dst)
		zero := lb_emit_const_nil(p, elem)
		fields := [4]lbValue{zero, zero, zero, zero}
		if checker.is_type_quaternion(dst) {
			// @QuaternionLayout
			if checker.is_type_quaternion(src) {
				for &field, i in fields {
					field = lb_emit_conv(p, lb_emit_struct_ev(p, value, i32(i)), elem)
				}
			} else if checker.is_type_complex(src) {
				fields[0] = lb_emit_conv(p, lb_emit_struct_ev(p, value, 1), elem)
				fields[3] = lb_emit_conv(p, lb_emit_struct_ev(p, value, 0), elem)
			} else {
				fields[3] = lb_emit_conv(p, value, elem)
			}
			return lb_build_struct_value(p, type, &fields[0], len(fields))
		}
		if checker.is_type_complex(src) {
			fields[0] = lb_emit_conv(p, lb_emit_struct_ev(p, value, 0), elem)
			fields[1] = lb_emit_conv(p, lb_emit_struct_ev(p, value, 1), elem)
		} else {
			fields[0] = lb_emit_conv(p, value, elem)
		}
		return lb_build_struct_value(p, type, &fields[0], 2)
	}

	if checker.is_type_array_like(dst) {
		return lb_conv_array(p, value, type, src, dst)
	}
	if dst.kind == .Type_Matrix {
		return lb_conv_matrix(p, value, type, src, dst)
	}
	if (src.kind == .Type_BitField &&
		   checker.are_types_identical(src.BitField.backing_type, dst)) ||
	   (dst.kind == .Type_BitField &&
			   checker.are_types_identical(dst.BitField.backing_type, src)) {
		return lb_emit_transmute(p, value, type)
	}

	fmt.panicf(
		"Invalid type conversion: '%s' to '%s' for procedure '%s'",
		strings.to_string(checker.type_to_string(value.type)),
		strings.to_string(checker.type_to_string(type)),
		p.name,
	)
}

lb_conv_array :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type, src, dst: ^Type,
) -> lbValue {
	elem := checker.base_array_type(dst)
	count := int(checker.get_array_type_count(dst))
	// A shallower array is broadcast even when its outer length matches.
	componentwise :=
		src.kind == .Type_Array &&
		dst.kind == .Type_Array &&
		src.Array.count == dst.Array.count &&
		checker.type_array_depth(src) == checker.type_array_depth(dst)
	from, broadcast: lbValue
	if componentwise {
		from = lb_address_from_load_or_generate_local(p, value)
	} else {
		broadcast = lb_emit_conv(p, value, elem)
	}
	result := lb_add_local_generated(p, type, componentwise)
	to := lb_addr_get_ptr(p, result)
	if checker.type_size_of(dst) <= checker.build_context.max_simd_align {
		for i in 0 ..< count {
			store_element(
				p,
				to,
				from,
				broadcast,
				elem,
				lb_const_int(p, checker.t_int, i64(i)),
			)
		}
	} else {
		loop := lb_loop_start(p, count, checker.t_int)
		store_element(p, to, from, broadcast, elem, loop.idx)
		lb_loop_end(p, loop)
	}
	return lb_addr_load(p, result)

	store_element :: proc(
		p: ^lbProcedure,
		to, from, broadcast: lbValue,
		elem: ^Type,
		index: lbValue,
	) {
		item := broadcast
		if from.node != 0 {
			item = lb_emit_conv(
				p,
				lb_emit_load_ptr(p, lb_emit_array_ep(p, from, index)),
				elem,
			)
		}
		dst := lb_emit_array_ep(p, to, index)
		lb_emit_store(p, {node = dst.node, type = elem}, item)
	}
}

lb_conv_matrix :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type, src, dst: ^Type,
) -> lbValue {
	rows, cols := int(dst.Matrix.row_count), int(dst.Matrix.column_count)
	elem := dst.Matrix.elem
	result := lb_add_local_generated(p, type, true)
	to := lb_addr_get_ptr(p, result)
	if src.kind != .Type_Matrix {
		assert(rows == cols)
		diag := lb_emit_conv(p, value, elem)
		for i in 0 ..< rows {
			dst := lb_emit_matrix_epi(p, to, i, i)
			lb_emit_store(p, {node = dst.node, type = elem}, diag)
		}
	} else if (rows == int(src.Matrix.row_count) &&
		   cols == int(src.Matrix.column_count)) ||
	   rows == cols {
		for col in 0 ..< cols {
			for row in 0 ..< rows {
				item: lbValue
				if row < int(src.Matrix.row_count) &&
				   col < int(src.Matrix.column_count) {
					item = lb_emit_conv(p, lb_emit_matrix_ev(p, value, row, col), elem)
				} else if row == col {
					item = lb_emit_const_value(p, elem, checker.exact_value_i64(1))
				} else {
					continue
				}
				dst := lb_emit_matrix_epi(p, to, row, col)
				lb_emit_store(p, {node = dst.node, type = elem}, item)
			}
		}
	} else {
		src_rows := int(src.Matrix.row_count)
		assert(rows * cols == src_rows * int(src.Matrix.column_count))
		if checker.are_types_identical(
			   checker.base_type(elem),
			   checker.base_type(src.Matrix.elem),
		   ) &&
		   checker.type_size_of(dst) == checker.type_size_of(src) {
			lb_mem_copy_overlapping(
				p,
				to,
				lb_address_from_load_or_generate_local(p, value),
				lb_const_int(p, checker.t_int, checker.type_size_of(dst)),
			)
		} else {
			for i in 0 ..< rows * cols {
				item := lb_emit_conv(
					p,
					lb_emit_matrix_ev(p, value, i % src_rows, i / src_rows),
					elem,
				)
				dst := lb_emit_matrix_epi(p, to, i % rows, i / rows)
				lb_emit_store(p, {node = dst.node, type = elem}, item)
			}
		}
	}
	return lb_addr_load(p, result)
}

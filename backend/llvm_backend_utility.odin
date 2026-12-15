package backend

import "../checker"
import "../vendored/odin-son/bac"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

// Odin/src/llvm_backend_utility.cpp at 709b1cf.

// Odin/src/llvm_backend_utility.cpp:3-41
lb_is_type_aggregate :: proc(t: ^Type) -> bool {
	t := checker.base_type(t)
	#partial switch t.kind {
	case checker.Type_Basic:
		#partial switch t.Basic.kind {
		case checker.Basic_string, checker.Basic_string16, checker.Basic_any:
			return true

		case checker.Basic_complex32,
		     checker.Basic_complex64,
		     checker.Basic_complex128,
		     checker.Basic_quaternion64,
		     checker.Basic_quaternion128,
		     checker.Basic_quaternion256:
			return true
		}

	case checker.Type_Pointer:
		return false

	case checker.Type_Array,
	     checker.Type_Slice,
	     checker.Type_Struct,
	     checker.Type_Union,
	     checker.Type_Tuple,
	     checker.Type_DynamicArray,
	     checker.Type_Map,
	     checker.Type_SimdVector:
		return true

	case checker.Type_Named:
		return lb_is_type_aggregate(t.Named.base)
	}

	return false
}

// Odin/src/llvm_backend_utility.cpp:43-49 (B5)
lb_emit_unreachable :: proc(p: ^lbProcedure) {
	lb_emit_trap(p)
}

// Odin/src/llvm_backend_utility.cpp:51-59
lb_correct_endianness :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	value := value
	src := checker.core_type(value.type)
	assert(checker.is_type_integer(src) || checker.is_type_float(src))
	if checker.is_type_different_to_arch_endianness(src) {
		platform_src_type := checker.integer_endian_type_to_platform_type(src)
		value = lb_emit_byte_swap(p, value, platform_src_type)
	}
	return value
}

// Odin/src/llvm_backend_utility.cpp:99-101 (B5)
lb_mem_zero_ptr_internal_size :: proc(
	p: ^lbProcedure,
	ptr: lbAddr,
	len: uint,
	alignment: u32,
	is_volatile: bool,
) {
	lb_mem_zero_ptr_internal_value(
		p,
		ptr,
		lb_const_int(p, checker.t_uintptr, i64(len)),
		alignment,
		is_volatile,
	)
}

// Odin/src/llvm_backend_utility.cpp:103-154 (B5)
lb_mem_zero_ptr_internal_value :: proc(
	p: ^lbProcedure,
	ptr: lbAddr,
	len: lbValue,
	alignment: u32,
	is_volatile: bool,
) {
	// TODO(bill): Determine when it is better to do the `*.inline` versions
	/**/
	/*signed*/
	lb_copy_memory(
		p,
		{node = ptr.node, type = checker.t_rawptr},
		{},
		len,
		false,
		is_volatile,
	)
}

lb_mem_zero_ptr_internal :: proc {
	lb_mem_zero_ptr_internal_size,
	lb_mem_zero_ptr_internal_value,
}

// Odin/src/llvm_backend_utility.cpp:156-182 (B5)
lb_mem_zero_ptr :: proc(
	p: ^lbProcedure,
	ptr: lbAddr,
	type: ^Type,
	alignment: u32,
) {
	size := checker.type_size_of(type)
	if size == 0 do return
	t := checker.base_type(type)
	if !lb_type_is_address(t) {
		if t.kind == .Type_Tuple do t = t.Tuple.variables[0].type
		dt := lb_scalar_dt(t)
		zero := lb_retain(p, bac.add_c_int(&p.ir, "zero", dt, 0))
		lb_emit_store(p, ptr, {node = zero, type = type})
		return
	}

	if t.kind == .Type_Tuple {
		// NOTE(bill): even though this should be safe, to keep ASAN happy, do not zero the implicit padding at the end
		i := len(t.Tuple.variables) - 1
		size =
			checker.type_offset_of(t, i64(i)) +
			checker.type_size_of(t.Tuple.variables[i].type)
	}
	// NOTE(bill): Enforce zeroing through memset to make sure padding is zeroed too
	lb_mem_zero_ptr_internal_size(p, ptr, uint(size), alignment, false)
}

// Odin/src/llvm_backend_utility.cpp:184-190 (B5)
lb_emit_select :: proc(
	p: ^lbProcedure,
	cond: lbValue,
	x: lbValue,
	y: lbValue,
) -> lbValue {
	return lb_scalar_select(p, cond, x, y)
}

// Odin/src/llvm_backend_utility.cpp:192-207 (B5)
lb_emit_min :: proc(
	p: ^lbProcedure,
	t: ^Type,
	x: lbValue,
	y: lbValue,
) -> lbValue {
	// NOTE(bill): f either operand is a NaN, returns NaN. Otherwise returns the lesser of the two arguments.
	// -0.0 is considered to be less than +0.0 for this intrinsic.
	// These semantics are specified by IEEE 754-2008.
	x, y := lb_emit_conv(p, x, t), lb_emit_conv(p, y, t)
	if checker.is_type_float(t) {
		return lb_emit_float_minmax(p, .Token_LtEq, x, y)
	}
	return lb_emit_select(p, lb_emit_comp(p, .Token_Lt, x, y), x, y)
}

// Odin/src/llvm_backend_utility.cpp:208-223 (B5)
lb_emit_max :: proc(
	p: ^lbProcedure,
	t: ^Type,
	x: lbValue,
	y: lbValue,
) -> lbValue {
	// NOTE(bill): If either operand is a NaN, returns NaN. Otherwise returns the greater of the two arguments.
	// -0.0 is considered to be less than +0.0 for this intrinsic.
	// These semantics are specified by IEEE 754-2008.
	x, y := lb_emit_conv(p, x, t), lb_emit_conv(p, y, t)
	if checker.is_type_float(t) {
		return lb_emit_float_minmax(p, .Token_GtEq, x, y)
	}
	return lb_emit_select(p, lb_emit_comp(p, .Token_Gt, x, y), x, y)
}

lb_emit_float_minmax :: proc(
	p: ^lbProcedure,
	pred: checker.TokenKind,
	x, y: lbValue,
) -> lbValue {
	// On the pinned amd64 target, minnum/maxnum prefer the number over a lone NaN
	// and retain the first operand for equal numbers, including signed zeros.
	x_valid := lb_emit_comp(p, .Token_CmpEq, x, x)
	y_nan := lb_emit_comp(p, .Token_NotEq, y, y)
	ordered := lb_emit_comp(p, pred, x, y)
	prefer_x := lb_emit_binop(
		p,
		.Or,
		ordered,
		lb_emit_binop(p, .And, x_valid, y_nan),
	)
	return lb_emit_select(p, prefer_x, x, y)
}

// Odin/src/llvm_backend_utility.cpp:226-231
lb_emit_clamp :: proc(
	p: ^lbProcedure,
	t: ^Type,
	x: lbValue,
	min: lbValue,
	max: lbValue,
) -> lbValue {
	z: lbValue
	z = lb_emit_max(p, t, x, min)
	z = lb_emit_min(p, t, z, max)
	return z
}

// Odin/src/llvm_backend_utility.cpp:233-249
lb_emit_string16 :: proc(
	p: ^lbProcedure,
	str_elem: lbValue,
	str_len: lbValue,
) -> lbValue {
	res := lb_add_local_generated(p, checker.t_string16, false)
	res_ptr := lb_addr_get_ptr(p, res)
	elem_ptr := lb_emit_struct_ep(p, res_ptr, 0)
	lb_emit_store(
		p,
		{node = elem_ptr.node, type = checker.type_deref(elem_ptr.type)},
		str_elem,
	)
	len_ptr := lb_emit_struct_ep(p, res_ptr, 1)
	lb_emit_store(
		p,
		{node = len_ptr.node, type = checker.type_deref(len_ptr.type)},
		str_len,
	)
	return lb_addr_load(p, res)
}

// Odin/src/llvm_backend_utility.cpp:252-268
lb_emit_string :: proc(
	p: ^lbProcedure,
	str_elem: lbValue,
	str_len: lbValue,
) -> lbValue {
	res := lb_add_local_generated(p, checker.t_string, false)
	res_ptr := lb_addr_get_ptr(p, res)
	elem_ptr := lb_emit_struct_ep(p, res_ptr, 0)
	lb_emit_store(
		p,
		{node = elem_ptr.node, type = checker.type_deref(elem_ptr.type)},
		str_elem,
	)
	len_ptr := lb_emit_struct_ep(p, res_ptr, 1)
	lb_emit_store(
		p,
		{node = len_ptr.node, type = checker.type_deref(len_ptr.type)},
		str_len,
	)
	return lb_addr_load(p, res)
}

// Odin/src/llvm_backend_utility.cpp:271-388 (B5)
lb_emit_transmute :: proc(
	p: ^lbProcedure,
	value: lbValue,
	t: ^Type,
) -> lbValue {
	assert(checker.type_size_of(value.type) == checker.type_size_of(t))
	if value.static_value != nil {
		result := lb_static_value(p.module, t, value.static_value.image)
		result.static_value.is_undef = value.static_value.is_undef
		return lb_materialize_static_value(p, result)
	}
	if !value.is_address && !lb_type_is_address(t) {
		return lb_scalar_transmute(p, value, t)
	}
	// NOTE(bill): Casting between an integer and a pointer cannot be done through a bitcast
	// NOTE(bill): The address of the result can be taken again (e.g. passed by pointer or put in an `any`) and is then assumed to be aligned for `t`.
	// Copy it when the source might be less aligned.
	// NOTE(bill): `s` is only guaranteed `type_align_of(src)` alignment, or less (e.g. `intrinsics.unaligned_load`)
	src := lb_address_from_load_or_generate_local(p, value)
	dst := lb_add_local_generated(p, t, false)
	size := lb_const_int(p, checker.t_int, checker.type_size_of(t))
	lb_mem_copy_non_overlapping(p, lb_addr_get_ptr(p, dst), src, size)
	if lb_type_is_address(t) {
		return {node = dst.node, type = t, is_address = true}
	}
	return lb_emit_load(p, dst)
}

// Odin/src/llvm_backend_utility.cpp:390-402 (B5)
lb_copy_value_to_ptr :: proc(
	p: ^lbProcedure,
	val: lbValue,
	new_type: ^Type,
	alignment: i64,
) -> lbValue {
	// ptr.kind = lbAddr_Context;
	assert(checker.are_types_identical(new_type, val.type))
	ptr := lb_add_local_generated_temp(p, new_type, alignment)
	lb_emit_store(p, ptr, val)
	return lb_addr_get_ptr(p, ptr)
}

// Odin/src/llvm_backend_utility.cpp:405-435
lb_soa_zip :: proc(
	p: ^lbProcedure,
	ce: ^checker.AstCallExpr,
	tv: checker.TypeAndValue,
) -> lbValue {
	assert(len(ce.args) > 0)

	allocator := checker.temporary_allocator()
	slices := make([]lbValue, len(ce.args), allocator)
	defer delete(slices, allocator)
	for i in 0 ..< len(slices) {
		arg := ce.args[i]
		if arg.kind == checker.Ast_FieldValue {
			arg = arg.FieldValue.value
		}
		slices[i] = lb_build_expr(p, arg)
		if p.current == nil || p.current.terminated {
			return {}
		}
		if i + 1 < len(slices) && slices[i].is_address {
			// A later argument can modify the slice header before we read its fields.
			slices[i] = lb_snapshot_value(p, slices[i])
		}
	}

	len_ := lb_slice_len(p, slices[0])
	for i := 1; i < len(slices); i += 1 {
		other_len := lb_slice_len(p, slices[i])
		len_ = lb_emit_min(p, checker.t_int, len_, other_len)
	}

	assert(checker.is_type_soa_struct(tv.type))
	res := lb_add_local_generated(p, tv.type, true)
	rp := lb_addr_get_ptr(p, res)
	for slice, i in slices {
		src := lb_slice_elem(p, slice)
		src = lb_emit_conv(
			p,
			src,
			checker.alloc_type_pointer_to_multi_pointer(src.type),
		)
		dst := lb_emit_struct_ep(p, rp, i32(i))
		lb_addr_store(
			p,
			{node = dst.node, type = checker.type_deref(dst.type)},
			src,
		)
	}
	len_dst := lb_emit_struct_ep(p, rp, i32(len(slices)))
	lb_addr_store(
		p,
		{node = len_dst.node, type = checker.type_deref(len_dst.type)},
		len_,
	)

	return lb_addr_load(p, res)
}

// Odin/src/llvm_backend_utility.cpp:437-450
// The `#soa[]` view of type `view_type` of the columns of the #soa array `soa` points to, from `column` on
lb_soa_split_view :: proc(
	p: ^lbProcedure,
	soa: lbValue,
	column: i32,
	view_type: ^Type,
) -> lbValue {
	t := checker.base_type(checker.type_deref(soa.type))
	count := i32(checker.soa_field_count(view_type))
	view := lb_add_local_generated(p, view_type, false)
	view_ptr := lb_addr_get_ptr(p, view)
	for i: i32 = 0; i < count; i += 1 {
		data := lb_emit_struct_ep(p, soa, column + i)
		data =
			lb_emit_array_epi(p, data, 0) if checker.soa_has_inline_fields(t) else lb_emit_load_ptr(p, data)
		dst := lb_emit_struct_ep(p, view_ptr, i)
		dst_type := checker.type_deref(dst.type)
		lb_addr_store(
			p,
			{node = dst.node, type = dst_type},
			lb_emit_conv(p, data, dst_type),
		)
	}
	len_dst := lb_emit_struct_ep(p, view_ptr, count)
	lb_addr_store(
		p,
		{node = len_dst.node, type = checker.type_deref(len_dst.type)},
		lb_soa_struct_len(p, soa),
	)
	return lb_addr_load(p, view)
}

// Odin/src/llvm_backend_utility.cpp:452-483
lb_soa_unzip :: proc(
	p: ^lbProcedure,
	ce: ^checker.AstCallExpr,
	tv: checker.TypeAndValue,
) -> lbValue {
	assert(len(ce.args) == 1)

	arg := lb_build_expr(p, ce.args[0])
	if p.current == nil || p.current.terminated {
		return {}
	}
	t := checker.base_type(arg.type)
	assert(
		checker.is_type_soa_struct(t) &&
		t.Struct.soa_kind == checker.StructSoa_Slice,
	)

	len_ := lb_soa_struct_len(p, arg)

	res := lb_add_local_generated(p, tv.type, true)
	rp := lb_addr_get_ptr(p, res)
	soa: lbValue
	is_tuple := checker.is_type_tuple(tv.type)
	result_count := i32(len(tv.type.Tuple.variables)) if is_tuple else 1
	column: i32 = 0
	for i: i32 = 0; i < result_count; i += 1 {
		result := tv.type.Tuple.variables[i].type if is_tuple else tv.type
		if checker.is_type_slice(result) {
			old_column := column
			column += 1
			ptr := lb_emit_struct_ev(p, arg, old_column)
			dst := lb_emit_struct_ep(p, rp, i) if is_tuple else rp
			lb_fill_slice(
				p,
				{node = dst.node, type = checker.type_deref(dst.type)},
				ptr,
				len_,
			)
			continue
		}
		// NOTE(bill): the `#soa[]` view of a `#soa_split` field's columns
		if soa.node == 0 {
			soa = lb_address_from_load_or_generate_local(p, arg)
		}
		dst := lb_emit_struct_ep(p, rp, i) if is_tuple else rp
		lb_addr_store(
			p,
			{node = dst.node, type = checker.type_deref(dst.type)},
			lb_soa_split_view(p, soa, column, result),
		)
		column += i32(checker.soa_field_count(result))
	}

	return lb_addr_load(p, res)
}

// Odin/src/llvm_backend_utility.cpp:485-513
lb_emit_try_lhs_rhs :: proc(
	p: ^lbProcedure,
	arg: ^checker.Ast,
	tv: checker.TypeAndValue,
	lhs_: ^lbValue,
	rhs_: ^lbValue,
) {
	lhs, rhs: lbValue

	value := lb_build_expr(p, arg)
	if p.current == nil || p.current.terminated {
		return
	}
	if checker.is_type_tuple(value.type) {
		n := i32(len(value.type.Tuple.variables) - 1)
		if len(value.type.Tuple.variables) == 1 {
			// No lhs
		} else if len(value.type.Tuple.variables) == 2 {
			lhs = lb_emit_tuple_ev(p, value, 0)
		} else {
			lhs_addr := lb_add_local_generated(p, tv.type, false)
			lhs_ptr := lb_addr_get_ptr(p, lhs_addr)
			for i: i32 = 0; i < n; i += 1 {
				dst := lb_emit_struct_ep(p, lhs_ptr, i)
				lb_addr_store(
					p,
					{node = dst.node, type = checker.type_deref(dst.type)},
					lb_emit_tuple_ev(p, value, i),
				)
			}
			lhs = lb_addr_load(p, lhs_addr)
		}
		rhs = lb_emit_tuple_ev(p, value, n)
	} else {
		rhs = value
	}

	assert(rhs.node != 0)

	if lhs_ != nil do lhs_^ = lhs
	if rhs_ != nil do rhs_^ = rhs
}

// Odin/src/llvm_backend_utility.cpp:516-526
lb_emit_try_has_value :: proc(p: ^lbProcedure, rhs: lbValue) -> lbValue {
	has_value: lbValue
	if checker.is_type_boolean(rhs.type) {
		has_value = rhs
	} else {
		if !checker.type_has_nil(rhs.type) {
			fmt.panicf("%s", strings.to_string(checker.type_to_string(rhs.type)))
		}
		has_value = lb_emit_comp_against_nil(p, checker.Token_CmpEq, rhs)
	}
	assert(has_value.node != 0)
	return has_value
}

// Odin/src/llvm_backend_utility.cpp:528-535
lb_is_type_trivial :: proc(type: ^Type) -> bool {
	bt := checker.base_type(type)
	if checker.is_type_integer(bt) ||
	   checker.is_type_float(bt) ||
	   checker.is_type_boolean(bt) ||
	   checker.is_type_pointer(bt) ||
	   checker.is_type_enum(bt) ||
	   checker.is_type_rune(bt) ||
	   checker.is_type_typeid(bt) {
		return true
	}
	return false
}

// Odin/src/llvm_backend_utility.cpp:537-540
lb_is_type_large_aggregate :: proc(m: ^lbModule, type: ^Type) -> bool {
	t := checker.base_type(checker.default_type(type))
	if checker.type_size_of(t) <= 64 {
		return false
	}
	#partial switch t.kind {
	case checker.Type_Array,
	     checker.Type_EnumeratedArray,
	     checker.Type_Matrix,
	     checker.Type_Slice,
	     checker.Type_DynamicArray,
	     checker.Type_FixedCapacityDynamicArray,
	     checker.Type_Map,
	     checker.Type_Struct,
	     checker.Type_Union,
	     checker.Type_SoaPointer:
		return true
	case checker.Type_Tuple:
		if len(t.Tuple.variables) == 1 {
			return lb_is_type_large_aggregate(m, t.Tuple.variables[0].type)
		}
		return true
	case checker.Type_BitField:
		return lb_is_type_large_aggregate(m, t.BitField.backing_type)
	case checker.Type_Generic:
		if t.Generic.specialized != nil {
			return lb_is_type_large_aggregate(m, t.Generic.specialized)
		}
	}
	return false
}

// Odin/src/llvm_backend_utility.cpp:542-576
lb_is_expr_trivial :: proc(e: ^checker.Ast) -> bool {
	type := checker.default_type(checker.type_of_expr(e))
	if lb_is_type_trivial(type) {
		e := checker.unparen_expr(e)
		tav := checker.type_and_value_of_expr(e)
		if tav.mode == checker.Addressing_Constant {
			return true
		}
		if e.kind == checker.Ast_Ident {
			return !is_thread_local(e)
		}
		if e.kind == checker.Ast_SelectorExpr {
			operand := checker.unparen_expr(e.SelectorExpr.expr)
			if operand != nil && operand.kind == checker.Ast_Ident {
				// If the operand is a pointer, thus deferences it, disallow it
				ot := checker.type_of_expr(operand)
				if ot == nil || checker.is_type_pointer(ot) {
					return false
				}
				return !is_thread_local(e) && !is_thread_local(operand)
			}
		}
		if e.kind == checker.Ast_UnaryExpr &&
		   e.UnaryExpr.op.kind != checker.Token_And {
			operand := checker.unparen_expr(e.UnaryExpr.expr)
			otav := checker.type_and_value_of_expr(operand)
			if otav.mode == checker.Addressing_Constant {
				return true
			}
			if operand.kind == checker.Ast_Ident {
				return !is_thread_local(operand)
			}
		}
	}
	return false

	is_thread_local :: proc(expr: ^checker.Ast) -> bool {
		e := checker.strip_entity_wrapping(checker.entity_from_expr(expr))
		return(
			e != nil &&
			e.kind == .Entity_Variable &&
			e.Variable.thread_local_model != "" \
		)
	}
}

// Odin/src/llvm_backend_utility.cpp:578-671
lb_emit_or_else :: proc(
	p: ^lbProcedure,
	arg: ^checker.Ast,
	else_expr: ^checker.Ast,
	tv: checker.TypeAndValue,
) -> lbValue {
	if arg.state_flags & checker.StateFlag_DirectiveWasFalse != 0 {
		return lb_build_expr(p, else_expr)
	}

	lhs, rhs: lbValue
	lb_emit_try_lhs_rhs(p, arg, tv, &lhs, &rhs)
	if p.current == nil || p.current.terminated {
		return {}
	}

	assert(else_expr != nil)

	type := checker.default_type(tv.type)

	if checker.is_diverging_expr(else_expr) {
		then := lb_create_block(p, "or_else.then")
		else_ := lb_create_block(p, "or_else.else")

		lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_)
		// NOTE(bill): else block needs to be straight afterwards to make sure that the actual value is used
		// from the then block
		lb_start_block(p, else_)

		lb_build_expr(p, else_expr)
		if p.current != nil && !p.current.terminated {
			lb_emit_unreachable(p) // add just in case
		}

		lb_start_block(p, then)
		if lhs.node != 0 && type != nil {
			return lb_emit_conv(p, lhs, type)
		}
		return {}
	} else {
		if lb_type_is_address(type) {
			// A union constant is built as an anonymous packed struct, which a phi cannot accept
			// alongside the named type it results in, even though the two are laid out identically
			res := lb_add_local_generated(p, type, false)

			then := lb_create_block(p, "or_else.then")
			done := lb_create_block(p, "or_else.done")
			else_ := lb_create_block(p, "or_else.else")

			branch := lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_)
			if branch.then_edge.enabled {
				lb_start_block(p, then)
				lb_addr_store(p, res, lb_emit_conv(p, lhs, type))
				lb_emit_jump(p, done)
			}

			if branch.else_edge.enabled {
				lb_start_block(p, else_)
				value := lb_build_expr(p, else_expr)
				if p.current != nil && !p.current.terminated {
					lb_addr_store(p, res, lb_emit_conv(p, value, type))
					lb_emit_jump(p, done)
				}
			}

			if len(done.incoming) == 0 {
				return {}
			}
			lb_start_block(p, done)
			return lb_addr_load(p, res)
		}
		if lb_is_type_trivial(type) && lb_is_expr_trivial(else_expr) {
			has_value := lb_emit_try_has_value(p, rhs)
			then_val := lb_emit_conv(p, lhs, type)
			else_val := lb_build_expr(p, else_expr)
			if p.current == nil || p.current.terminated {
				return {}
			}
			else_val = lb_emit_conv(p, else_val, type)
			return lb_emit_select(p, has_value, then_val, else_val)
		}

		incoming_values: [2]lbValue
		incoming_edges: [2]^lbEdge

		then := lb_create_block(p, "or_else.then")
		done := lb_create_block(p, "or_else.done") // NOTE(bill): Append later
		else_ := lb_create_block(p, "or_else.else")

		branch := lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_)
		if branch.then_edge.enabled {
			lb_start_block(p, then)
			incoming_values[0] = lb_emit_conv(p, lhs, type)
			incoming_edges[0] = lb_emit_jump(p, done)
		}

		if branch.else_edge.enabled {
			lb_start_block(p, else_)
			value := lb_build_expr(p, else_expr)
			if p.current != nil && !p.current.terminated {
				incoming_values[1] = lb_emit_conv(p, value, type)
				incoming_edges[1] = lb_emit_jump(p, done)
			}
		}
		if len(done.incoming) == 0 {
			return {}
		}
		lb_start_block(p, done)

		res := lb_create_phi(p, "", type)
		for edge, i in incoming_edges {
			if edge != nil {
				lb_add_phi_incoming(res, edge, incoming_values[i])
			}
		}
		return res.value
	}
}

// Odin/src/llvm_backend_utility.cpp:676-725
lb_emit_or_return :: proc(
	p: ^lbProcedure,
	arg: ^checker.Ast,
	tv: checker.TypeAndValue,
) -> lbValue {
	lhs, rhs: lbValue
	lb_emit_try_lhs_rhs(p, arg, tv, &lhs, &rhs)
	if p.current == nil || p.current.terminated {
		return {}
	}

	// NOTE(bplu4t2f):
	//     We must store the debug location before the or_return machinery, so that we can
	//     restore it for the "continue_block". Otherwise the source location of the assignment
	//     that is happening in the "continue" case is still stuck at the end of the "return_block".
	//     That means the cursor would jump to the closing brace of a `defer` statement,
	//     if the current scope has one, since that's running at the end of the "return" case.

	return_block := lb_create_block(p, "or_return.return")
	continue_block := lb_create_block(p, "or_return.continue")

	lb_emit_if(p, lb_emit_try_has_value(p, rhs), continue_block, return_block)
	lb_start_block(p, return_block)
	{
		proc_type := checker.base_type(p.type)
		results := proc_type.Proc.results
		assert(results != nil && results.kind == checker.Type_Tuple)
		tuple := &results.Tuple

		assert(len(tuple.variables) != 0)

		end_entity := tuple.variables[len(tuple.variables) - 1]
		rhs = lb_emit_conv(p, rhs, end_entity.type)
		if p.type.Proc.has_named_results {
			assert(len(end_entity.token.string) != 0)

			// NOTE(bill): store the named values before returning
			found := checker.map_must_get(&p.values, end_entity)^
			lb_addr_store(
				p,
				{node = found.node, type = checker.type_deref(found.type)},
				rhs,
			)

			lb_build_return_stmt(p, {}, checker.ast_token(arg).pos)
		} else {
			assert(len(tuple.variables) == 1)
			lb_build_return_stmt_internal(p, rhs, checker.ast_token(arg).pos)
		}
	}

	// NOTE: The debug source location is still at the end of whatever the return case was doing.
	lb_start_block(p, continue_block)
	if tv.type != nil {
		return lb_emit_conv(p, lhs, tv.type)
	}
	return {}
}

// Odin/src/llvm_backend_utility.cpp:728-734
lb_emit_increment :: proc(p: ^lbProcedure, addr: lbValue) {
	assert(checker.is_type_pointer(addr.type))
	type := checker.type_deref(addr.type)
	v_one := lb_emit_const_value(p, type, checker.exact_value_i64(1))
	value := lb_emit_arith(
		p,
		checker.Token_Add,
		lb_emit_load_ptr(p, addr),
		v_one,
		type,
	)
	lb_addr_store(p, {node = addr.node, type = type}, value)
}

// Odin/src/llvm_backend_utility.cpp:736-770 (B5)
lb_emit_byte_swap :: proc(
	p: ^lbProcedure,
	value: lbValue,
	end_type: ^Type,
) -> lbValue {
	return lb_scalar_byte_swap(p, value, end_type)
}

// Odin/src/llvm_backend_utility.cpp:775-786 (B5)
lb_emit_count_ones :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(p, x, type, .BuiltinProc_count_ones)
}

// Odin/src/llvm_backend_utility.cpp:788-795
lb_emit_count_zeros :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(p, x, type, .BuiltinProc_count_zeros)
}

// Odin/src/llvm_backend_utility.cpp:799-813 (B5)
lb_emit_count_trailing_zeros :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(
		p,
		x,
		type,
		.BuiltinProc_count_trailing_zeros,
	)
}

// Odin/src/llvm_backend_utility.cpp:815-829 (B5)
lb_emit_count_leading_zeros :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(
		p,
		x,
		type,
		.BuiltinProc_count_leading_zeros,
	)
}

// Odin/src/llvm_backend_utility.cpp:833-836
lb_emit_count_trailing_ones :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(
		p,
		x,
		type,
		.BuiltinProc_count_trailing_ones,
	)
}

// Odin/src/llvm_backend_utility.cpp:838-841
lb_emit_count_leading_ones :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(
		p,
		x,
		type,
		.BuiltinProc_count_leading_ones,
	)
}

// Odin/src/llvm_backend_utility.cpp:845-857 (B5)
lb_emit_reverse_bits :: proc(
	p: ^lbProcedure,
	x: lbValue,
	type: ^Type,
) -> lbValue {
	return lb_emit_builtin_bit_intrinsic(p, x, type, .BuiltinProc_reverse_bits)
}

// Odin/src/llvm_backend_utility.cpp:860-906
lb_emit_union_cast_only_ok_check :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type: ^Type,
	pos: checker.TokenPos,
) -> lbValue {
	assert(checker.is_type_tuple(type))
	value := value
	src_type := value.type
	is_ptr := checker.is_type_pointer(src_type)

	// IMPORTANT NOTE(bill): This assumes that the value is completely ignored
	// so when it does an assignment, it complete ignores the value.
	// Just make it two booleans and ignore the first one
	//
	// _, ok := x.(T);
	//
	ok_type := type.Tuple.variables[1].type
	gen_tuple_types := [2]^Type{ok_type, ok_type}
	gen_tuple := checker.alloc_type_tuple_from_field_types(
		&gen_tuple_types[0],
		len(gen_tuple_types),
		false,
		true,
	)
	v := lb_add_local_generated(p, gen_tuple, false)

	if is_ptr {
		value = lb_addr_load(
			p,
			{node = value.node, type = checker.type_deref(src_type)},
		)
	}
	src := checker.base_type(checker.type_deref(src_type))
	if !checker.is_type_union(src) {
		fmt.panicf("%s", checker.type_to_string(src_type))
	}
	dst := type.Tuple.variables[0].type

	cond: lbValue
	if checker.is_type_union_maybe_pointer(src) {
		data := lb_emit_transmute(p, value, dst)
		cond = lb_emit_comp_against_nil(p, checker.Token_NotEq, data)
	} else {
		vt := checker.type_info_variant_shim_type(src, dst)
		tag := lb_emit_union_tag_value(p, value)
		index := checker.union_variant_index_checked(src, vt if vt != nil else dst)
		dst_tag := lb_const_int(p, checker.union_tag_type(src), index)
		cond = lb_emit_comp(p, checker.Token_CmpEq, tag, dst_tag)
	}

	gep1 := lb_emit_struct_ep(p, lb_addr_get_ptr(p, v), 1)
	lb_addr_store(p, {node = gep1.node, type = ok_type}, cond)

	return lb_addr_load(p, v)
}

// Odin/src/llvm_backend_utility.cpp:908-1021
lb_emit_union_cast :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type: ^Type,
	pos: checker.TokenPos,
) -> lbValue {
	value := value
	src_type := value.type
	is_ptr := checker.is_type_pointer(src_type)

	is_tuple := true
	tuple := type
	if type.kind != checker.Type_Tuple {
		is_tuple = false
		tuple = checker.make_optional_ok_type(type, true)
	}

	v := lb_add_local_generated(p, tuple, true)

	if is_ptr {
		value = lb_addr_load(
			p,
			{node = value.node, type = checker.type_deref(src_type)},
		)
	}
	src := checker.base_type(checker.type_deref(src_type))
	if !checker.is_type_union(src) {
		fmt.panicf("%s", checker.type_to_string(src_type))
	}
	dst := tuple.Tuple.variables[0].type
	ok_type := tuple.Tuple.variables[1].type

	value_ := lb_address_from_load_or_generate_local(p, value)
	vt := checker.type_info_variant_shim_type(src, dst)

	if (p.state_flags & checker.StateFlag_no_type_assert) != 0 && !is_tuple {
		// no tag check, just load the variant data at the front
		if vt != nil {
			stored := lb_emit_load_ptr(p, lb_emit_union_variant_ptr(p, value_, vt))
			return lb_addr_load(p, {node = stored.node, type = dst})
		}
		ptr := lb_emit_union_variant_ptr(p, value_, dst)
		return lb_addr_load(p, {node = ptr.node, type = dst})
	}

	tag, dst_tag, cond, data: lbValue

	v_ptr := lb_addr_get_ptr(p, v)
	gep0 := lb_emit_struct_ep(p, v_ptr, 0)
	gep1 := lb_emit_struct_ep(p, v_ptr, 1)
	result_addr := lbAddr {
		node = gep0.node,
		type = dst,
	}
	ok_addr := lbAddr {
		node = gep1.node,
		type = ok_type,
	}

	if checker.is_type_union_maybe_pointer(src) {
		data = lb_emit_load_ptr(p, lb_emit_union_variant_ptr(p, value_, dst))
	} else {
		tag = lb_emit_load_ptr(p, lb_emit_union_tag_ptr(p, value_))
		index := checker.union_variant_index_checked(src, vt if vt != nil else dst)
		dst_tag = lb_const_int(p, checker.union_tag_type(src), index)
	}

	ok_block := lb_create_block(p, "union_cast.ok")
	end_block := lb_create_block(p, "union_cast.end")

	if data.node != 0 {
		assert(checker.is_type_union_maybe_pointer(src))
		cond = lb_emit_comp_against_nil(p, checker.Token_NotEq, data)
	} else {
		cond = lb_emit_comp(p, checker.Token_CmpEq, tag, dst_tag)
	}

	lb_emit_if(p, cond, ok_block, end_block)
	lb_start_block(p, ok_block)

	if data.node == 0 {
		if vt != nil {
			stored := lb_emit_load_ptr(p, lb_emit_union_variant_ptr(p, value_, vt))
			data = lb_addr_load(p, {node = stored.node, type = dst})
		} else {
			ptr := lb_emit_union_variant_ptr(p, value_, dst)
			data = lb_addr_load(p, {node = ptr.node, type = dst})
		}
	}
	lb_emit_store(p, result_addr, data)
	lb_addr_store(p, ok_addr, lb_const_int(p, checker.t_bool, 1))

	lb_emit_jump(p, end_block)
	lb_start_block(p, end_block)

	if !is_tuple {
		if !checker.build_context.no_type_assert {
			assert((p.state_flags & checker.StateFlag_no_type_assert) == 0)
			// NOTE(bill): Panic on invalid conversion
			dst_type := tuple.Tuple.variables[0].type

			arg_count := 7
			if checker.build_context.no_rtti {
				arg_count = 4
			}

			ok := lb_emit_load(p, ok_addr)
			args := make(
				[dynamic]lbValue,
				arg_count,
				allocator = checker.permanent_allocator(),
			)
			args[0] = ok

			pos_args := slice.into_dynamic(args[1:])
			resize(&pos_args, len(args) - 1)
			lb_set_file_line_col(p, pos_args, pos)

			if !checker.build_context.no_rtti {
				args[4] = lb_const_int(
					p,
					checker.t_typeid,
					transmute(i64)lb_typeid(src_type),
				)
				args[5] = lb_const_int(
					p,
					checker.t_typeid,
					transmute(i64)lb_typeid(vt if vt != nil else dst_type),
				)
				args[6] = lb_emit_conv(p, value_, checker.t_rawptr)
			}

			name: cstring = "type_assertion_check2_contextless"
			if len(p.context_stack) > 0 {
				name = "type_assertion_check2_with_context"
			}
			lb_emit_runtime_call(p, name, args[:])
		}

		return lb_addr_load(p, result_addr)
	}
	return lb_addr_load(p, v)
}

// Odin/src/llvm_backend_utility.cpp:1023-1099
lb_emit_any_cast_addr :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type: ^Type,
	pos: checker.TokenPos,
) -> lbAddr {
	value := value
	src_type := value.type

	if checker.is_type_pointer(src_type) {
		value = lb_addr_load(
			p,
			{node = value.node, type = checker.type_deref(src_type)},
		)
	}

	is_tuple := true
	tuple := type
	if type.kind != checker.Type_Tuple {
		is_tuple = false
		tuple = checker.make_optional_ok_type(type, true)
	}
	dst_type := tuple.Tuple.variables[0].type

	if (p.state_flags & checker.StateFlag_no_type_assert) != 0 && !is_tuple {
		// just do a bit cast of the data at the front
		ptr := lb_emit_struct_ev(p, value, 0)
		ptr = lb_emit_conv(p, ptr, checker.alloc_type_pointer(type))
		return {node = ptr.node, type = type}
	}

	v := lb_add_local_generated(p, tuple, true)

	dst_typeid := lb_const_int(
		p,
		checker.t_typeid,
		transmute(i64)lb_typeid(dst_type),
	)
	any_typeid := lb_emit_struct_ev(p, value, 1)

	ok_block := lb_create_block(p, "any_cast.ok")
	end_block := lb_create_block(p, "any_cast.end")
	cond := lb_emit_comp(p, checker.Token_CmpEq, any_typeid, dst_typeid)
	lb_emit_if(p, cond, ok_block, end_block)
	lb_start_block(p, ok_block)

	v_ptr := lb_addr_get_ptr(p, v)
	gep0 := lb_emit_struct_ep(p, v_ptr, 0)
	gep1 := lb_emit_struct_ep(p, v_ptr, 1)

	any_data := lb_emit_struct_ev(p, value, 0)
	ptr := lb_emit_conv(p, any_data, checker.alloc_type_pointer(dst_type))
	data := lb_addr_load(p, {node = ptr.node, type = dst_type})
	lb_emit_store(p, {node = gep0.node, type = dst_type}, data)
	lb_addr_store(
		p,
		{node = gep1.node, type = tuple.Tuple.variables[1].type},
		lb_const_int(p, checker.t_bool, 1),
	)

	lb_emit_jump(p, end_block)
	lb_start_block(p, end_block)

	if !is_tuple {
		v_ptr := lb_addr_get_ptr(p, v)
		// NOTE(bill): Panic on invalid conversion
		if !checker.build_context.no_type_assert {
			ok := lb_emit_load_ptr(p, lb_emit_struct_ep(p, v_ptr, 1))

			arg_count := 7
			if checker.build_context.no_rtti {
				arg_count = 4
			}
			args := make(
				[dynamic]lbValue,
				arg_count,
				allocator = checker.permanent_allocator(),
			)
			args[0] = ok

			pos_args := slice.into_dynamic(args[1:])
			resize(&pos_args, len(args) - 1)
			lb_set_file_line_col(p, pos_args, pos)

			if !checker.build_context.no_rtti {
				args[4] = any_typeid
				args[5] = dst_typeid
				args[6] = lb_emit_struct_ev(p, value, 0)
			}
			name: cstring = "type_assertion_check2_contextless"
			if len(p.context_stack) > 0 {
				name = "type_assertion_check2_with_context"
			}
			lb_emit_runtime_call(p, name, args[:])
		}

		result_ptr := lb_emit_struct_ep(p, v_ptr, 0)
		return {node = result_ptr.node, type = dst_type}
	}
	return v
}

// Odin/src/llvm_backend_utility.cpp:1100-1102
lb_emit_any_cast :: proc(
	p: ^lbProcedure,
	value: lbValue,
	type: ^Type,
	pos: checker.TokenPos,
) -> lbValue {
	return lb_addr_load(p, lb_emit_any_cast_addr(p, value, type, pos))
}

// Odin/src/llvm_backend_utility.cpp:1106-1122
lb_find_or_generate_context_ptr :: proc(p: ^lbProcedure) -> lbAddr {
	if len(p.context_stack) > 0 {
		return p.context_stack[len(p.context_stack) - 1].ctx
	}

	pt := checker.base_type(p.type)
	assert(pt.kind == checker.Type_Proc)
	assert(pt.Proc.calling_convention != checker.ProcCC_Odin)

	c := lb_add_local_generated(p, checker.t_context, true)
	c.kind = lbAddr_Context
	lb_emit_init_context(p, c)
	lb_push_context_onto_stack(p, c)

	return c
}

// Odin/src/llvm_backend_utility.cpp:1145-1147 (B5)
lb_is_plain_load :: proc(p: ^lbProcedure, value: lbValue) -> bool {
	_, ok := lb_load_address(p, value)
	return ok
}

// Odin/src/llvm_backend_utility.cpp:1176-1189 (B5)
lb_address_from_load_or_generate_local :: proc(
	p: ^lbProcedure,
	value: lbValue,
) -> lbValue {
	if value.is_address {
		return lb_addr_get_ptr(p, {node = value.node, type = value.type})
	}
	assert(checker.is_type_typed(value.type))
	return lb_copy_value_to_ptr(p, value, value.type, 0)
}

// Odin/src/llvm_backend_utility.cpp:1190-1199 (B5)
lb_known_value_address_alignment :: proc(
	p: ^lbProcedure,
	value: lbValue,
	ptr: lbValue,
	assumed: i64,
) -> i64 {
	return lb_pointer_alignment(p, ptr.node)
}

// Odin/src/llvm_backend_utility.cpp:1201-1208 (B5)
lb_aligned_address_from_load_or_generate_local :: proc(
	p: ^lbProcedure,
	value: lbValue,
) -> lbValue {
	ptr := lb_address_from_load_or_generate_local(p, value)
	alignment := checker.type_align_of(value.type)
	if lb_known_value_address_alignment(p, value, ptr, alignment) < alignment {
		return lb_copy_value_to_ptr(p, value, value.type, alignment)
	}
	return ptr
}

// Odin/src/llvm_backend_utility.cpp:1209-1219 (B5)
lb_address_from_load :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	addr, ok := lb_load_address(p, value)
	assert(ok, "lb_address_from_load")
	return lb_addr_get_ptr(p, addr)
}

// Odin/src/llvm_backend_utility.cpp:1412-1442 (B5)
lb_emit_struct_ep_internal :: proc(
	p: ^lbProcedure,
	s: lbValue,
	index: i32,
	result_type: ^Type,
) -> lbValue {
	// NOTE(bill): this cannot be replaced with lb_emit_epi
	// gb_printf_err("%s\n", type_to_string(s.type));
	// gb_printf_err("%s\n", LLVMPrintTypeToString(LLVMTypeOf(s.value)));
	// gb_printf_err("%d\n", index);
	return lb_emit_field_ptr_at_offset(
		p,
		s,
		checker.type_offset_of(checker.type_deref(s.type), i64(index)),
		result_type,
	)
}

// Odin/src/llvm_backend_utility.cpp:1444-1459
lb_emit_tuple_ep :: proc(
	p: ^lbProcedure,
	ptr: lbValue,
	index: i32,
) -> lbValue {
	t := checker.type_deref(ptr.type)
	assert(checker.is_type_tuple(t))
	result_type := t.Tuple.variables[index].type

	res: lbValue
	tf := checker.map_get(&p.tuple_fix_map, ptr.node)
	if tf != nil {
		res = tf.values[index]
		assert(checker.are_types_identical(res.type, result_type))
		res = lb_address_from_load_or_generate_local(p, res)
	} else {
		offset := checker.type_offset_of(t, i64(index))
		res = lb_emit_field_ptr_at_offset(p, ptr, offset, result_type)
	}
	return res
}

// Odin/src/llvm_backend_utility.cpp:1462-1581
lb_emit_struct_ep :: proc(p: ^lbProcedure, s: lbValue, index: i32) -> lbValue {
	s := s
	assert(checker.is_type_pointer(s.type))
	t := checker.base_type(checker.type_deref(s.type))
	layout_type := t
	result_type: ^Type

	if checker.is_type_struct(t) {
		result_type = checker.get_struct_field_type(t, int(index))
	} else if checker.is_type_union(t) {
		assert(index == -1)
		return lb_emit_union_tag_ptr(p, s)
	} else if checker.is_type_tuple(t) {
		return lb_emit_tuple_ep(p, s, index)
	} else if checker.is_type_complex(t) {
		ft := checker.base_complex_elem_type(t)
		switch index {
		case 0, 1:
			offset := i64(index) * checker.type_size_of(ft)
			return lb_emit_field_ptr_at_offset(p, s, offset, ft)
		}
	} else if checker.is_type_quaternion(t) {
		ft := checker.base_complex_elem_type(t)
		switch index {
		case 0, 1, 2, 3:
			offset := i64(index) * checker.type_size_of(ft)
			return lb_emit_field_ptr_at_offset(p, s, offset, ft)
		case -1:
			return lb_emit_field_ptr_at_offset(
				p,
				s,
				0,
				checker.alloc_type_array(ft, 3),
			)
		}
	} else if checker.is_type_slice(t) {
		switch index {
		case 0:
			result_type = checker.alloc_type_pointer(t.Slice.elem)
		case 1:
			result_type = checker.t_int
		}
	} else if checker.is_type_string16(t) {
		switch index {
		case 0:
			result_type = checker.t_u16_ptr
		case 1:
			result_type = checker.t_int
		}
	} else if checker.is_type_string(t) {
		switch index {
		case 0:
			result_type = checker.t_u8_ptr
		case 1:
			result_type = checker.t_int
		}
	} else if checker.is_type_any(t) {
		switch index {
		case 0:
			result_type = checker.t_rawptr
		case 1:
			result_type = checker.t_typeid
		case:
			panic("index > 1")
		}
	} else if checker.is_type_dynamic_array(t) {
		switch index {
		case 0:
			result_type = checker.alloc_type_pointer(t.DynamicArray.elem)
		case 1, 2:
			result_type = checker.t_int
		case 3:
			result_type = checker.t_allocator
		}
	} else if checker.is_type_fixed_capacity_dynamic_array(t) {
		switch index {
		case 0:
			result_type = checker.alloc_type_array(
				t.FixedCapacityDynamicArray.elem,
				t.FixedCapacityDynamicArray.capacity,
			)
		case 1:
			result_type = checker.t_int
		}
	} else if checker.is_type_map(t) {
		checker.init_map_internal_debug_types(t)
		layout_type = checker.t_raw_map
		itp := checker.alloc_type_pointer(layout_type)
		s = lb_emit_transmute(p, s, itp)

		switch index {
		case 0, 1, 2:
			result_type = checker.get_struct_field_type(layout_type, int(index))
		}
	} else if checker.is_type_array(t) {
		return lb_emit_array_epi(p, s, int(index))
	} else if checker.is_type_soa_pointer(t) {
		switch index {
		case 0:
			result_type := checker.alloc_type_pointer(t.SoaPointer.elem)
			return lb_emit_field_ptr_at_offset(p, s, 0, result_type)
		case 1:
			offset := checker.type_size_of(checker.t_int)
			return lb_emit_field_ptr_at_offset(p, s, offset, checker.t_int)
		}
	} else {
		fmt.panicf(
			"TODO(bill): struct_gep type: %s, %d",
			strings.to_string(checker.type_to_string(s.type)),
			index,
		)
	}

	if result_type == nil {
		fmt.panicf("%s %d", strings.to_string(checker.type_to_string(t)), index)
	}
	offset := checker.type_offset_of(layout_type, i64(index))

	bt := checker.base_type(t)
	is_packed: bool
	align_min, align_max: i64
	if bt.kind == checker.Type_Struct {
		is_packed = bt.Struct.is_packed
		align_max = bt.Struct.custom_max_field_align
		align_min = bt.Struct.custom_min_field_align
		align_custom := bt.Struct.custom_align
		if align_custom != 0 {
			align_max =
				min(align_max, align_custom) if align_max != 0 else align_custom
		}
		assert(align_min == 0 || align_max == 0 || align_min <= align_max)
	}

	return lb_emit_field_ptr_at_offset(
		p,
		s,
		offset,
		result_type,
		is_packed,
		align_min,
		align_max,
	)
}

// Odin/src/llvm_backend_utility.cpp:1583-1611
lb_emit_tuple_ev :: proc(
	p: ^lbProcedure,
	value: lbValue,
	index: i32,
) -> lbValue {
	t := value.type
	assert(checker.is_type_tuple(t))
	result_type := t.Tuple.variables[index].type

	res: lbValue
	tf := checker.map_get(&p.tuple_fix_map, value.node)
	if tf != nil {
		res = tf.values[index]
		assert(checker.are_types_identical(res.type, result_type))
	} else {
		if len(t.Tuple.variables) == 1 {
			assert(index == 0)
			return {value.node, result_type, value.is_address, nil}
		}
		assert(value.is_address)
		storage := lbValue {
			node = value.node,
			type = checker.alloc_type_pointer(t),
		}
		offset := checker.type_offset_of(t, i64(index))
		ptr := lb_emit_field_ptr_at_offset(p, storage, offset, result_type)
		original_ptr: lbValue
		if _, ok := lb_load_address(p, value); ok {
			original := lb_address_from_load(p, value)
			original_ptr =
				ptr if original.node == storage.node else lb_emit_field_ptr_at_offset(p, original, offset, result_type)
		}
		res = lb_emit_projected_load(p, ptr, original_ptr)
	}
	return res
}

// Odin/src/llvm_backend_utility.cpp:1613-1748
lb_emit_struct_ev :: proc(p: ^lbProcedure, s: lbValue, index: i32) -> lbValue {
	t := checker.base_type(s.type)
	if checker.is_type_tuple(t) {
		return lb_emit_tuple_ev(p, s, index)
	}

	assert(s.is_address)
	storage := lbValue {
		node = s.node,
		type = checker.alloc_type_pointer(s.type),
	}
	if lb_is_plain_load(p, s) {
		ptr := lb_emit_struct_ep(p, storage, index)
		original := lb_address_from_load(p, s)
		original_ptr :=
			ptr if original.node == storage.node else lb_emit_struct_ep(p, original, index)
		return lb_emit_projected_load(p, ptr, original_ptr)
	}

	valid_index := true
	#partial switch t.kind {
	case checker.Type_Basic:
		#partial switch t.Basic.kind {
		case checker.Basic_string16,
		     checker.Basic_string,
		     checker.Basic_any,
		     checker.Basic_complex32,
		     checker.Basic_complex64,
		     checker.Basic_complex128:
			valid_index = index == 0 || index == 1
		case checker.Basic_quaternion64,
		     checker.Basic_quaternion128,
		     checker.Basic_quaternion256:
			valid_index = -1 <= index && index <= 3
		case:
			valid_index = false
		}
	case checker.Type_Struct, checker.Type_Array:
	case checker.Type_Union:
		assert(index == -1)
		return lb_emit_union_tag_value(p, s)
	case checker.Type_Slice,
	     checker.Type_FixedCapacityDynamicArray,
	     checker.Type_SoaPointer:
		valid_index = index == 0 || index == 1
	case checker.Type_DynamicArray:
		valid_index = 0 <= index && index < 4
	case checker.Type_Map:
		valid_index = 0 <= index && index < 3
	case:
		fmt.panicf(
			"TODO(bill): struct_ev type: %s, %d",
			strings.to_string(checker.type_to_string(s.type)),
			index,
		)
	}

	if !valid_index {
		fmt.panicf(
			"%s, %d",
			strings.to_string(checker.type_to_string(s.type)),
			index,
		)
	}
	ptr := lb_emit_struct_ep(p, storage, index)
	return lb_emit_projected_load(p, ptr, {})
}

// Odin/src/llvm_backend_utility.cpp:1750-1842
lb_emit_deep_field_gep :: proc(
	p: ^lbProcedure,
	e: lbValue,
	sel: checker.Selection,
) -> lbValue {
	e := e
	assert(len(sel.index) > 0)
	type := checker.type_deref(e.type)

	for i := 0; i < len(sel.index); i += 1 {
		index := i32(sel.index[i])
		if checker.is_type_pointer(type) {
			type = checker.type_deref(type)
			e = lb_emit_load_ptr(p, e)
		}
		type = checker.core_type(type)

		if type.kind == checker.Type_SoaPointer {
			// #soa pointer is {^container, index}; index into the selected
			// column, then keep walking remaining selection indices (e.g. `using`)
			addr := lb_emit_struct_ep(p, e, 0)
			soa_index := lb_emit_struct_ep(p, e, 1)
			addr = lb_emit_load_ptr(p, addr)
			soa_index = lb_emit_load_ptr(p, soa_index)

			t := checker.base_type(checker.type_deref(addr.type))
			assert(checker.is_type_soa_struct(t))

			column: i32
			next := i
			split := checker.soa_split_select(t.Struct.soa_elem, sel, &next, &column)
			assert(split == nil, "a '#soa_split' field has no address")
			i = next - 1

			arr := lb_emit_struct_ep(p, addr, column)
			if checker.soa_has_inline_fields(t) {
				e = lb_emit_array_ep(p, arr, soa_index)
			} else {
				e = lb_emit_ptr_offset(p, lb_emit_load_ptr(p, arr), soa_index)
			}
			e.type = checker.alloc_type_multi_pointer_to_pointer(e.type)
			type = checker.type_deref(e.type)

		} else if checker.is_type_quaternion(type) {
			e = lb_emit_struct_ep(p, e, index)
		} else if checker.is_type_raw_union(type) {
			type = checker.get_struct_field_type(type, int(index))
			e = lb_emit_struct_ep(p, e, index)
		} else if checker.is_type_struct(type) {
			type = checker.get_struct_field_type(type, int(index))
			e = lb_emit_struct_ep(p, e, index)
		} else if type.kind == checker.Type_Union {
			assert(index == -1)
			type = checker.t_type_info_ptr
			e = lb_emit_struct_ep(p, e, index)
		} else if type.kind == checker.Type_Tuple {
			type = type.Tuple.variables[index].type
			e = lb_emit_struct_ep(p, e, index)
		} else if type.kind == checker.Type_Basic {
			#partial switch type.Basic.kind {
			case checker.Basic_any:
				if index == 0 {
					type = checker.t_rawptr
				} else if index == 1 {
					type = checker.t_typeid
				}
				e = lb_emit_struct_ep(p, e, index)
			case checker.Basic_string:
				e = lb_emit_struct_ep(p, e, index)
			case checker.Basic_string16:
				e = lb_emit_struct_ep(p, e, index)
			case:
				fmt.panicf(
					"un-gep-able type %s",
					strings.to_string(checker.type_to_string(type)),
				)
			}
		} else if type.kind == checker.Type_Slice {
			e = lb_emit_struct_ep(p, e, index)
		} else if type.kind == checker.Type_DynamicArray {
			e = lb_emit_struct_ep(p, e, index)
		} else if type.kind == checker.Type_Array {
			e = lb_emit_array_epi(p, e, int(index))
		} else if type.kind == checker.Type_Map {
			e = lb_emit_struct_ep(p, e, index)
		} else {
			fmt.panicf(
				"un-gep-able type %s",
				strings.to_string(checker.type_to_string(type)),
			)
		}
	}

	return e
}

// Odin/src/llvm_backend_utility.cpp:1845-1849
lb_emit_deep_field_ev :: proc(
	p: ^lbProcedure,
	e: lbValue,
	sel: checker.Selection,
) -> lbValue {
	ptr: lbValue
	if e.is_address {
		ptr = {
			node = e.node,
			type = checker.alloc_type_pointer(e.type),
		}
	} else {
		ptr = lb_address_from_load_or_generate_local(p, e)
	}
	res := lb_emit_deep_field_gep(p, ptr, sel)
	return lb_emit_load_ptr(p, res)
}

// Odin/src/llvm_backend_utility.cpp:1852-1873 (B5)
lb_emit_array_ep :: proc(
	p: ^lbProcedure,
	s: lbValue,
	index: lbValue,
) -> lbValue {
	st := checker.base_type(checker.type_deref(s.type))
	assert(
		checker.is_type_array(st) ||
		checker.is_type_enumerated_array(st) ||
		checker.is_type_matrix(st) ||
		checker.is_type_simd_vector(st),
	)
	elem := checker.base_array_type(st)
	ptr := lbValue {
		node = s.node,
		type = checker.alloc_type_pointer(elem),
	}
	return lb_offset_pointer_index(
		p,
		ptr,
		elem,
		lb_emit_conv(p, index, checker.t_int),
	)
}

// Odin/src/llvm_backend_utility.cpp:1875-1888
lb_emit_array_epi_proc :: proc(
	p: ^lbProcedure,
	s: lbValue,
	index: int,
) -> lbValue {
	t := s.type
	assert(checker.is_type_pointer(t))
	st := checker.base_type(checker.type_deref(t))

	assert(0 <= index)
	if checker.is_type_fixed_capacity_dynamic_array(st) {
		data := lb_emit_struct_ep(p, s, 0)
		return lb_emit_array_ep(
			p,
			data,
			lb_const_int(p, checker.t_int, i64(index)),
		)
	}

	if !checker.is_type_array(st) &&
	   !checker.is_type_enumerated_array(st) &&
	   !checker.is_type_matrix(st) &&
	   !checker.is_type_simd_vector(st) {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(st)))
	}
	return lb_emit_array_ep(p, s, lb_const_int(p, checker.t_int, i64(index)))
}

// Odin/src/llvm_backend_utility.cpp:1889-1901 (B5)
lb_emit_array_epi_module :: proc(
	m: ^lbModule,
	s: lbValue,
	index: int,
) -> lbValue {
	array := checker.base_type(checker.type_deref(s.type))
	assert(index >= 0)
	if array.kind == .Type_FixedCapacityDynamicArray {
		elem := array.FixedCapacityDynamicArray.elem
		return lb_static_ptr_add(
			m,
			s,
			checker.alloc_type_pointer(elem),
			i64(index) * checker.type_size_of(elem),
		)
	}
	assert(checker.is_type_array_like(array) || checker.is_type_matrix(array))
	elem := checker.base_array_type(array)
	offset := i64(index) * checker.type_size_of(elem)
	return lb_static_ptr_add(m, s, checker.alloc_type_pointer(elem), offset)
}

lb_emit_array_epi :: proc {
	lb_emit_array_epi_proc,
	lb_emit_array_epi_module,
}

lb_emit_array_ev :: proc(
	p: ^lbProcedure,
	value: lbValue,
	index: int,
) -> lbValue {
	storage := lb_address_from_load_or_generate_local(p, value)
	ptr := lb_emit_array_epi(p, storage, index)
	original_ptr: lbValue
	if _, ok := lb_load_address(p, value); ok {
		original := lb_address_from_load(p, value)
		original_ptr = lb_emit_array_epi(p, original, index)
	}
	return lb_emit_projected_load(p, ptr, original_ptr)
}

// Odin/src/llvm_backend_utility.cpp:1903-1916 (B5)
lb_emit_ptr_offset :: proc(
	p: ^lbProcedure,
	ptr: lbValue,
	index: lbValue,
) -> lbValue {
	return lb_emit_ptr_offset_raw(p, ptr, lb_emit_conv(p, index, checker.t_int))
}

// Odin/src/llvm_backend_utility.cpp:1918-1927 (B5)
lb_const_ptr_offset :: proc(
	m: ^lbModule,
	ptr: lbValue,
	index: lbValue,
) -> lbValue {
	assert(
		index.static_value != nil && len(index.static_value.image.relocs) == 0,
	)
	bits := lb_data_read_bits(index.static_value.image.bytes)
	width := uint(8 * len(index.static_value.image.bytes))
	assert(width > 0 && width <= 64)
	signed := transmute(i64)(bits << (64 - width)) >> (64 - width)
	stride := checker.type_size_of(checker.type_deref(ptr.type, true))
	return lb_static_ptr_add(m, ptr, ptr.type, signed * stride)
}

// Odin/src/llvm_backend_utility.cpp:1929-1947
lb_emit_matrix_epi :: proc(
	p: ^lbProcedure,
	s: lbValue,
	row: int,
	column: int,
) -> lbValue {
	t := s.type
	assert(checker.is_type_pointer(t))
	mt := checker.base_type(checker.type_deref(t))

	if !checker.is_type_matrix(mt) || !mt.Matrix.is_row_major {
		if column == 0 {
			if !checker.is_type_matrix(mt) && !checker.is_type_array_like(mt) {
				fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(mt)))
			}
			return lb_emit_array_ep(p, s, lb_const_int(p, checker.t_int, i64(row)))
		} else if row == 0 && checker.is_type_array_like(mt) {
			return lb_emit_array_ep(
				p,
				s,
				lb_const_int(p, checker.t_int, i64(column)),
			)
		}
	}

	if !checker.is_type_matrix(mt) {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(mt)))
	}

	offset := checker.matrix_indices_to_offset(mt, i64(row), i64(column))
	return lb_emit_array_ep(p, s, lb_const_int(p, checker.t_int, offset))
}

// Odin/src/llvm_backend_utility.cpp:1949-1984
lb_emit_matrix_ep :: proc(
	p: ^lbProcedure,
	s: lbValue,
	row: lbValue,
	column: lbValue,
) -> lbValue {
	t := s.type
	assert(checker.is_type_pointer(t))
	mt := checker.base_type(checker.type_deref(t))
	if !checker.is_type_matrix(mt) {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(mt)))
	}

	stride_elems := checker.matrix_type_stride_in_elems(mt)
	stride := lb_const_int(p, checker.t_int, stride_elems)

	row := lb_emit_conv(p, row, checker.t_int)
	column := lb_emit_conv(p, column, checker.t_int)

	major, minor := column, row
	if mt.Matrix.is_row_major {
		major, minor = row, column
	}

	// A constant index must remain available for the base symbol's byte addend.
	major_bits, major_is_const := lb_immediate_integer(p, major)
	minor_bits, minor_is_const := lb_immediate_integer(p, minor)
	if major_is_const && minor_is_const {
		index := minor_bits + major_bits * stride_elems
		return lb_emit_array_ep(p, s, lb_const_int(p, checker.t_int, index))
	}

	index := lb_emit_binop(p, .Add, minor, lb_emit_binop(p, .Mul, major, stride))
	return lb_emit_array_ep(p, s, index)
}

// Odin/src/llvm_backend_utility.cpp:1986-2005
lb_emit_matrix_ev :: proc(
	p: ^lbProcedure,
	s: lbValue,
	row: int,
	column: int,
) -> lbValue {
	t := s.type
	mt := checker.base_type(t)
	if !checker.is_type_matrix(mt) {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(mt)))
	}

	stride_elems := checker.matrix_type_stride_in_elems(mt)

	index: i64 = -1
	if mt.Matrix.is_row_major {
		index = i64(column) + i64(row) * stride_elems
	} else {
		index = i64(row) + i64(column) * stride_elems
	}

	assert(s.is_address)
	ptr := lbValue {
		node = s.node,
		type = checker.alloc_type_pointer(t),
	}
	res := lb_emit_array_ep(p, ptr, lb_const_int(p, checker.t_int, index))
	return lb_emit_load_ptr(p, res)
}

// Odin/src/llvm_backend_utility.cpp:2007-2017
lb_fill_slice :: proc(
	p: ^lbProcedure,
	slice: lbAddr,
	base_elem: lbValue,
	len: lbValue,
) {
	base_elem := base_elem
	t := lb_addr_type(slice)
	assert(checker.is_type_slice(t))
	ptr := lb_addr_get_ptr(p, slice)
	data := lb_emit_struct_ep(p, ptr, 0)
	data_type := checker.type_deref(data.type)
	if checker.are_types_identical(
		checker.type_deref(base_elem.type, true),
		checker.type_deref(data_type, true),
	) {
		base_elem = lb_emit_conv(p, base_elem, data_type)
	}
	lb_emit_store(p, {node = data.node, type = data_type}, base_elem)
	len_ptr := lb_emit_struct_ep(p, ptr, 1)
	lb_emit_store(
		p,
		{node = len_ptr.node, type = checker.type_deref(len_ptr.type)},
		len,
	)
}

// Odin/src/llvm_backend_utility.cpp:2018-2028
lb_fill_string :: proc(
	p: ^lbProcedure,
	string: lbAddr,
	base_elem: lbValue,
	len: lbValue,
) {
	base_elem := base_elem
	t := lb_addr_type(string)
	assert(checker.is_type_string(t))
	ptr := lb_addr_get_ptr(p, string)
	data := lb_emit_struct_ep(p, ptr, 0)
	data_type := checker.type_deref(data.type)
	if checker.are_types_identical(
		checker.type_deref(base_elem.type, true),
		checker.type_deref(data_type, true),
	) {
		base_elem = lb_emit_conv(p, base_elem, data_type)
	}
	lb_emit_store(p, {node = data.node, type = data_type}, base_elem)
	len_ptr := lb_emit_struct_ep(p, ptr, 1)
	lb_emit_store(
		p,
		{node = len_ptr.node, type = checker.type_deref(len_ptr.type)},
		len,
	)
}

// Odin/src/llvm_backend_utility.cpp:2030-2037 (B5)
lb_emit_struct_iv :: proc(
	p: ^lbProcedure,
	agg: lbValue,
	field: lbValue,
	index: i32,
) -> lbValue {
	field := field
	assert(agg.is_address)
	addr := lb_add_local_generated(p, agg.type, false)
	lb_emit_store(p, addr, agg)
	ptr := lb_emit_struct_ep(p, lb_addr_get_ptr(p, addr), index)
	field_type := checker.type_deref(ptr.type)
	if !checker.are_types_identical(field.type, field_type) {
		field = lb_emit_conv(p, field, field_type)
	}
	lb_emit_store(p, {node = ptr.node, type = field_type}, field)
	return {node = addr.node, type = agg.type, is_address = true}
}

// Odin/src/llvm_backend_utility.cpp:2039-2049 (B5)
lb_build_struct_value :: proc(
	p: ^lbProcedure,
	type: ^Type,
	fields: [^]lbValue,
	count: int,
) -> lbValue {
	// agg.value = LLVMGetPoison(llvm_type);
	t := checker.base_type(type)
	if t.kind == .Type_Tuple && len(t.Tuple.variables) == 1 {
		assert(count == 1)
		return fields[0]
	}
	assert(lb_type_is_address(type))
	addr := lb_add_local_generated(p, type, true)
	ptr := lb_addr_get_ptr(p, addr)
	for i in 0 ..< count {
		field := fields[i]
		dst := lb_emit_struct_ep(p, ptr, i32(i))
		field_type := checker.type_deref(dst.type)
		if !checker.are_types_identical(field.type, field_type) {
			field = lb_emit_conv(p, field, field_type)
		}
		lb_emit_store(p, {node = dst.node, type = field_type}, field)
	}
	return {node = addr.node, type = addr.type, is_address = true}
}

// Odin/src/llvm_backend_utility.cpp:2051-2055
lb_make_slice_value :: proc(
	p: ^lbProcedure,
	slice_type: ^Type,
	elem: lbValue,
	len: lbValue,
) -> lbValue {
	assert(checker.is_type_slice(slice_type))
	fields := [2]lbValue{elem, len}
	return lb_build_struct_value(p, slice_type, raw_data(fields[:]), 2)
}

// Odin/src/llvm_backend_utility.cpp:2057-2061
lb_make_string_value :: proc(
	p: ^lbProcedure,
	string_type: ^Type,
	elem: lbValue,
	len: lbValue,
) -> lbValue {
	assert(checker.is_type_string(string_type))
	fields := [2]lbValue{elem, len}
	return lb_build_struct_value(p, string_type, raw_data(fields[:]), 2)
}

// Odin/src/llvm_backend_utility.cpp:2064-2071
lb_string_elem :: proc(p: ^lbProcedure, string: lbValue) -> lbValue {
	t := checker.base_type(string.type)
	if t.kind == checker.Type_Basic && t.Basic.kind == checker.Basic_string16 {
		return lb_emit_struct_ev(p, string, 0)
	}
	assert(t.kind == checker.Type_Basic && t.Basic.kind == checker.Basic_string)
	return lb_emit_struct_ev(p, string, 0)
}

// Odin/src/llvm_backend_utility.cpp:2072-2079
lb_string_len :: proc(p: ^lbProcedure, string: lbValue) -> lbValue {
	t := checker.base_type(string.type)
	if t.kind == checker.Type_Basic && t.Basic.kind == checker.Basic_string16 {
		return lb_emit_struct_ev(p, string, 1)
	}
	if t.kind != checker.Type_Basic || t.Basic.kind != checker.Basic_string {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(t)))
	}
	return lb_emit_struct_ev(p, string, 1)
}

// Odin/src/llvm_backend_utility.cpp:2081-2086
lb_cstring_len :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	assert(checker.is_type_cstring(value.type))
	args := make([]lbValue, 1, checker.permanent_allocator())
	args[0] = lb_emit_conv(p, value, checker.t_cstring)
	return lb_emit_runtime_call(p, "cstring_len", args)
}

// Odin/src/llvm_backend_utility.cpp:2087-2092
lb_cstring16_len :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	assert(checker.is_type_cstring16(value.type))
	args := make([]lbValue, 1, checker.permanent_allocator())
	args[0] = lb_emit_conv(p, value, checker.t_cstring16)
	return lb_emit_runtime_call(p, "cstring16_len", args)
}

// Odin/src/llvm_backend_utility.cpp:2095-2099
lb_array_elem :: proc(p: ^lbProcedure, array_ptr: lbValue) -> lbValue {
	t := checker.type_deref(array_ptr.type)
	assert(checker.is_type_array(t))
	return lb_emit_struct_ep(p, array_ptr, 0)
}

// Odin/src/llvm_backend_utility.cpp:2101-2104
lb_slice_elem :: proc(p: ^lbProcedure, slice: lbValue) -> lbValue {
	assert(checker.is_type_slice(slice.type))
	return lb_emit_struct_ev(p, slice, 0)
}

// Odin/src/llvm_backend_utility.cpp:2105-2108
lb_slice_len :: proc(p: ^lbProcedure, slice: lbValue) -> lbValue {
	assert(checker.is_type_slice(slice.type))
	return lb_emit_struct_ev(p, slice, 1)
}

// Odin/src/llvm_backend_utility.cpp:2109-2112
lb_dynamic_array_elem :: proc(p: ^lbProcedure, da: lbValue) -> lbValue {
	assert(checker.is_type_dynamic_array(da.type))
	return lb_emit_struct_ev(p, da, 0)
}

// Odin/src/llvm_backend_utility.cpp:2113-2116
lb_dynamic_array_len :: proc(p: ^lbProcedure, da: lbValue) -> lbValue {
	assert(checker.is_type_dynamic_array(da.type))
	return lb_emit_struct_ev(p, da, 1)
}

// Odin/src/llvm_backend_utility.cpp:2117-2120
lb_dynamic_array_cap :: proc(p: ^lbProcedure, da: lbValue) -> lbValue {
	assert(checker.is_type_dynamic_array(da.type))
	return lb_emit_struct_ev(p, da, 2)
}

// Odin/src/llvm_backend_utility.cpp:2122-2125
lb_fixed_capacity_dynamic_array_len :: proc(
	p: ^lbProcedure,
	da: lbValue,
) -> lbValue {
	assert(checker.is_type_fixed_capacity_dynamic_array(da.type))
	return lb_emit_struct_ev(p, da, 1)
}

// Odin/src/llvm_backend_utility.cpp:2127-2131
lb_map_len :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	if !checker.is_type_map(value.type) &&
	   !checker.are_types_identical(value.type, checker.t_raw_map) {
		fmt.assertf(
			false,
			"%s",
			strings.to_string(checker.type_to_string(value.type)),
		)
	}
	len := lb_emit_struct_ev(p, value, 1)
	return lb_emit_conv(p, len, checker.t_int)
}

// Odin/src/llvm_backend_utility.cpp:2132-2138
lb_map_len_ptr :: proc(p: ^lbProcedure, map_ptr: lbValue) -> lbValue {
	type := map_ptr.type
	assert(checker.is_type_pointer(type))
	type = checker.type_deref(type)
	if !checker.is_type_map(type) &&
	   !checker.are_types_identical(type, checker.t_raw_map) {
		fmt.assertf(false, "%s", strings.to_string(checker.type_to_string(type)))
	}
	return lb_emit_struct_ep(p, map_ptr, 1)
}

// Odin/src/llvm_backend_utility.cpp:2140-2152
lb_map_cap :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	if !checker.is_type_map(value.type) &&
	   !checker.are_types_identical(value.type, checker.t_raw_map) {
		fmt.assertf(
			false,
			"%s",
			strings.to_string(checker.type_to_string(value.type)),
		)
	}
	zero := lb_const_int(p, checker.t_uintptr, 0)
	one := lb_const_int(p, checker.t_uintptr, 1)

	mask := lb_const_int(p, checker.t_uintptr, runtime.MAP_CACHE_LINE_SIZE - 1)

	data := lb_emit_struct_ev(p, value, 0)
	log2_cap := lb_emit_arith(
		p,
		checker.Token_And,
		data,
		mask,
		checker.t_uintptr,
	)
	cap := lb_emit_arith(p, checker.Token_Shl, one, log2_cap, checker.t_uintptr)
	cmp := lb_emit_comp(p, checker.Token_CmpEq, data, zero)
	return lb_emit_conv(p, lb_emit_select(p, cmp, zero, cap), checker.t_int)
}

// Odin/src/llvm_backend_utility.cpp:2154-2165
lb_map_data_uintptr :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	assert(
		checker.is_type_map(value.type) ||
		checker.are_types_identical(value.type, checker.t_raw_map),
	)
	data := lb_emit_struct_ev(p, value, 0)
	mask_value: u64 = 0
	if checker.build_context.ptr_size == 4 {
		mask_value = 0xffffffff &~ (runtime.MAP_CACHE_LINE_SIZE - 1)
	} else {
		mask_value = 0xffffffffffffffff &~ (runtime.MAP_CACHE_LINE_SIZE - 1)
	}
	mask := lb_const_int(p, checker.t_uintptr, transmute(i64)mask_value)
	return lb_emit_arith(p, checker.Token_And, data, mask, checker.t_uintptr)
}

// Odin/src/llvm_backend_utility.cpp:2168-2192
lb_soa_struct_len :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	t := checker.base_type(value.type)
	is_ptr := false
	if checker.is_type_pointer(t) {
		is_ptr = true
		t = checker.base_type(checker.type_deref(t))
	}

	if t.Struct.soa_kind == checker.StructSoa_Fixed {
		return lb_const_int(p, checker.t_int, i64(t.Struct.soa_count))
	}

	assert(
		t.Struct.soa_kind == checker.StructSoa_Slice ||
		t.Struct.soa_kind == checker.StructSoa_Dynamic ||
		t.Struct.soa_kind == checker.StructSoa_FixedCapacityDynamic,
	)

	n := checker.soa_field_count(t)

	if is_ptr {
		v := lb_emit_struct_ep(p, value, i32(n))
		return lb_emit_load_ptr(p, v)
	}
	return lb_emit_struct_ev(p, value, i32(n))
}

// Odin/src/llvm_backend_utility.cpp:2194-2216
lb_soa_struct_cap :: proc(p: ^lbProcedure, value: lbValue) -> lbValue {
	t := checker.base_type(value.type)

	is_ptr := false
	if checker.is_type_pointer(t) {
		is_ptr = true
		t = checker.base_type(checker.type_deref(t))
	}

	if checker.soa_has_inline_fields(t) {
		return lb_const_int(p, checker.t_int, i64(t.Struct.soa_count))
	}

	assert(t.Struct.soa_kind == checker.StructSoa_Dynamic)

	n := checker.soa_field_count(t) + 1

	if is_ptr {
		v := lb_emit_struct_ep(p, value, i32(n))
		return lb_emit_load_ptr(p, v)
	}
	return lb_emit_struct_ev(p, value, i32(n))
}

// Odin/src/llvm_backend_utility.cpp:2218-2260 (B5)
lb_emit_mul_add :: proc(
	p: ^lbProcedure,
	a: lbValue,
	b: lbValue,
	c: lbValue,
	t: ^Type,
) -> lbValue {
	a, b, c :=
		lb_emit_conv(p, a, t), lb_emit_conv(p, b, t), lb_emit_conv(p, c, t)
	// NOTE: using the intrinsic when not supported causes slow codegen (See #2928).
	if checker.is_type_float(t) &&
	   checker.type_size_of(t) >= 4 &&
	   !checker.is_type_different_to_arch_endianness(t) &&
	   checker.check_target_feature_is_enabled("fma", nil) {
		args := [3]lbValue{a, b, c}
		name := "fmaf" if checker.type_size_of(t) == 4 else "fma"
		return lb_emit_c_scalar_call(p, name, args[:], t)
	}
	x := lb_emit_arith(p, .Token_Mul, a, b, t)
	return lb_emit_arith(p, .Token_Add, x, c, t)
}

// Odin/src/llvm_backend_utility.cpp:2287-2289 (B5)
llvm_basic_shuffle :: proc(
	p: ^lbProcedure,
	vector: lbValue,
	mask: []u32,
	type: ^Type,
) -> lbValue {
	assert(vector.is_address)
	assert(int(checker.get_array_type_count(type)) == len(mask))
	result := lb_add_local_generated(p, type, false)
	dst := lb_addr_get_ptr(p, result)
	src := lb_address_from_load_or_generate_local(p, vector)
	elem := checker.base_array_type(type)
	for index, i in mask {
		lane := lb_emit_array_epi(p, dst, i)
		item := lb_emit_load_ptr(p, lb_emit_array_epi(p, src, int(index)))
		lb_emit_store(p, {node = lane.node, type = elem}, item)
	}
	return {node = result.node, type = type, is_address = true}
}

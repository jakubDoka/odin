package backend_spike

import "../../backend"
import "../../checker"
import "../../vendored/odin-son/bac"
import "../../vendored/odin-son/utils/arna"
import "core:fmt"
import "core:mem"
import "core:os"

foreign import libc "system:c"
foreign libc {
	mmap :: proc "c" (addr: rawptr, size: uint, prot, flags, fd: i32, offset: i64) -> rawptr ---
	mprotect :: proc "c" (addr: rawptr, size: uint, prot: i32) -> i32 ---
	munmap :: proc "c" (addr: rawptr, size: uint) -> i32 ---
}

Level :: struct {
	name:  string,
	flags: bac.Opt_Flags,
	mode:  bac.Regalloc_Mode,
}

LEVELS :: [?]Level {
	{"none-quick", {}, .with_scan},
	{"none", {}, .with_coloring},
	{"moderate-quick", {.Widen, .Local_Peeps}, .with_scan},
	{"moderate", {.Widen, .Local_Peeps}, .with_coloring},
	{"all", {.Widen, .Local_Peeps, .Mem_Opt, .Loop_Opt}, .with_coloring},
	{"aggresive", ~bac.Opt_Flags{}, .with_coloring},
}

P :: backend.lbProcedure
V :: backend.lbValue
create :: backend.lb_create_block
start :: backend.lb_start_block
jump :: backend.lb_emit_jump
branch :: backend.lb_emit_if
ret :: backend.lb_emit_return
load :: backend.lb_emit_load
store :: backend.lb_emit_store
op :: backend.lb_emit_binop
cmp :: backend.lb_emit_compare

c :: proc(p: ^P, bits: i64) -> V {
	return backend.lb_const_int(p, checker.t_i64, bits)
}

main :: proc() {
	#assert(ODIN_OS == .Linux && ODIN_ARCH == .amd64)
	arna.init_scratch(64 * 1024 * 1024)
	defer arna.deinit_scratch()
	checker.init_build_context(nil, .Subtarget_Default)
	checker.init_universal()

	if len(os.args) == 3 && os.args[1] == "infinite" {
		for level in LEVELS {
			if level.name != os.args[2] do continue
			build_and_run(level, "infinite", build_infinite, nil)
			panic("native infinite loop returned")
		}
		panic("unknown level")
	}

	for level in LEVELS {
		build_and_run(
			level,
			"nested-if",
			build_nested,
			{{-5, 11}, {0, 12}, {2, 12}, {9, 13}},
		)
		build_and_run(
			level,
			"labeled-loop",
			build_loop,
			{{0, 0}, {3, 5}, {5, 6}, {20, 6}},
		)
		build_and_run(
			level,
			"switch-late-default",
			build_switch,
			{{1, 60}, {2, 30}, {7, 50}},
		)
		build_and_run(
			level,
			"short-circuit-nway-phi",
			build_short_circuit,
			{{-1, 11}, {0, 11}, {1, 28}, {2, 39}},
		)
		build_and_run(
			level,
			"late-forward-resume-unreachable",
			build_late,
			{{-8, -8}, {4, 4}},
		)
		build_and_run(
			level,
			"constant-cancel-low-bit",
			build_cancel,
			{{0, 22}, {1, 21}, {2, 22}, {3, 21}},
		)
		build_and_run(level, "loop-without-backedge", build_dissolve, {{42, 42}})
		build_and_run(
			level,
			"loop-with-explicit-value-phi",
			build_loop_phi,
			{{0, 0}, {2, 3}, {7, 7}},
		)
		build_and_run(
			level,
			"call-load-store-conversion",
			build_call,
			{{-7, -13}, {321, 131}, {65536, 1}},
			build_callee,
		)
		build_and_run(
			level,
			"float-local-conversion",
			build_float,
			{{-3, -4}, {0, 0}, {3, 4}},
		)
		fmt.printf("%s: 10 procedures, 31 native results passed\n", level.name)
	}
}

Build :: proc(p: ^P, arg: V)
Vector :: struct {
	arg, expected: i64,
}

build_and_run :: proc(
	level: Level,
	name: string,
	build: Build,
	vectors: []Vector,
	callee: Build = nil,
) {
	storage: arna.Allocator
	output: [6]arna.Allocator
	storage_err := arna.init(&storage, 4 * 1024 * 1024)
	assert(storage_err == nil)
	defer arna.destroy(&storage)
	for &arena in output {
		err := arna.init(&arena, 1024 * 1024)
		assert(err == nil)
	}
	defer {for &arena in output do arna.destroy(&arena)}

	buf := bac.Codegen_Emit_Buf {
		&output[0],
		&output[1],
		&output[2],
		&output[3],
		&output[4],
		&output[5],
	}
	context.allocator = arna.allocator(&storage)
	variant := bac.Codegen_Output{}
	if callee != nil {
		variant = emit(callee, level, buf)
		assert(len(variant.relocs) == 0 && len(variant.constants) == 0)
	}

	code := emit(build, level, buf)
	start := len(variant.code)
	data := start + len(code.code)
	constant_offset := 0
	for reloc in code.relocs {
		if reloc.kind != .Global do continue
		assert(constant_offset == 0 && reloc.id >= bac.RELOC_BIG_CONSTANT_BASE)
		constant_offset = int(reloc.id - bac.RELOC_BIG_CONSTANT_BASE)
		align := int(code.constants[constant_offset - 1])
		data =
			mem.align_forward_int(data + constant_offset, align) - constant_offset
	}

	size := uint(data + len(code.constants))
	bytes := mmap(nil, size, 3, 0x22, -1, 0)
	assert(uintptr(bytes) != max(uintptr))
	defer {
		unmapped := munmap(bytes, size)
		assert(unmapped == 0)
	}
	memory := ([^]u8)(bytes)[:size]
	copy(memory, variant.code)
	copy(memory[start:data], code.code)
	copy(memory[data:], code.constants)
	call_relocs := 0
	for reloc in code.relocs {
		assert(reloc.size == .r32 && reloc.scale_pow == 0)
		next := start + int(reloc.offset)
		target: int
		#partial switch reloc.kind {
		case .Text:
			assert(reloc.id == 1 && next >= 5 && memory[next - 5] == 0xe8)
			call_relocs += 1
		case .Global:
			target = data + constant_offset
		case:
			panic("unhandled spike relocation")
		}
		disp: i32
		mem.copy(&disp, &memory[next - 4], 4)
		disp += i32(target - next)
		mem.copy(&memory[next - 4], &disp, 4)
	}
	fmt.assertf(
		call_relocs == int(callee != nil),
		"%s: wrong call relocation count",
		name,
	)

	protected := mprotect(bytes, size, 5)
	assert(protected == 0)
	native := transmute(proc "c" (_: i64) -> i64)&memory[start]
	if name == "infinite" {
		fmt.printf("%s: entering native infinite loop\n", level.name)
		native(0)
	}
	for v in vectors {
		got := native(v.arg)
		fmt.assertf(
			got == v.expected,
			"%s/%s(%d): got %d, want %d",
			level.name,
			name,
			v.arg,
			got,
			v.expected,
		)
	}

	emit :: proc(
		build: Build,
		level: Level,
		buf: bac.Codegen_Emit_Buf,
	) -> bac.Codegen_Output {
		graph: arna.Allocator
		graph_err := arna.init(&graph, 64 * 1024 * 1024)
		assert(graph_err == nil)
		// bac.compact moves graph.ptr; release the original reservation.
		reserved := graph
		defer arna.destroy(&reserved)
		p: P
		args := backend.lb_begin_procedure(
			&p,
			&graph,
			&arna.scratch,
			{checker.t_i64},
			checker.t_i64,
		)
		build(&p, args[0])
		backend.lb_finish_procedure(&p, level.flags)
		return backend.lb_emit_proc_code(&p, buf, level.mode)
	}
}

build_nested :: proc(p: ^P, x: V) {
	outer_yes, outer_no := create(p, "outer.yes"), create(p, "outer.no")
	inner_yes, inner_no := create(p, "inner.yes"), create(p, "inner.no")
	branch(p, cmp(p, .Lt, x, c(p, 5)), outer_yes, outer_no)

	start(p, outer_yes)
	branch(p, cmp(p, .Lt, x, c(p, 0)), inner_yes, inner_no)
	start(p, inner_yes)
	ret(p, c(p, 11))
	start(p, inner_no)
	ret(p, c(p, 12))
	start(p, outer_no)
	ret(p, c(p, 13))
}

build_loop :: proc(p: ^P, n: V) {
	index := backend.lb_add_local(p, "i", checker.t_i64, zeroed = true)
	sum := backend.lb_add_local(p, "sum", checker.t_i64, zeroed = true)
	head, body, done :=
		create(p, "slot-loop", is_loop = true),
		create(p, "body"),
		create(p, "done")
	odd, even := create(p, "continue.label"), create(p, "even")
	update := create(p, "add")
	jump(p, head)

	start(p, head)
	i := load(p, index)
	branch(p, cmp(p, .Lt, i, n), body, done)
	start(p, body)
	branch(p, op(p, .And, i, c(p, 1)), odd, even)
	start(p, odd)
	store(p, sum, op(p, .Add, load(p, sum), c(p, 1)))
	store(p, index, op(p, .Add, i, c(p, 1)))
	jump(p, head)
	start(p, even)
	branch(p, cmp(p, .Ge, i, c(p, 4)), done, update)
	start(p, update)
	store(p, sum, op(p, .Add, load(p, sum), op(p, .Add, i, c(p, 1))))
	store(p, index, op(p, .Add, i, c(p, 1)))
	jump(p, head)
	start(p, done)
	ret(p, load(p, sum))
}

build_switch :: proc(p: ^P, x: V) {
	sum := backend.lb_add_local(p, "sum", checker.t_i64, zeroed = true)
	one, two, default_block :=
		create(p, "case.1"), create(p, "case.2"), create(p, "default")
	backend.lb_emit_switch(p, x, {{c(p, 1), one}, {c(p, 2), two}}, default_block)

	start(p, one)
	store(p, sum, c(p, 10))
	jump(p, default_block)
	start(p, two)
	ret(p, op(p, .Add, load(p, sum), c(p, 30)))
	jumped := jump(p, default_block)
	assert(jumped == nil)
	start(p, default_block)
	store(p, sum, op(p, .Add, load(p, sum), c(p, 20)))
	jump(p, two)
}

build_short_circuit :: proc(p: ^P, x: V) {
	rhs, yes, merge := create(p, "rhs"), create(p, "yes"), create(p, "merge")
	local := backend.lb_add_local(
		p,
		"short-circuit-effect",
		checker.t_i64,
		zeroed = true,
	)
	lhs := branch(p, cmp(p, .Gt, x, c(p, 0)), rhs, merge)
	start(p, rhs)
	store(p, local, c(p, 7))
	rhs_branch := branch(p, cmp(p, .Gt, x, c(p, 1)), yes, merge)
	start(p, yes)
	third := jump(p, merge)

	start(p, merge)
	phi := backend.lb_create_phi(p, "v", checker.t_i64)
	// Deliberately pass incoming values in a different order than the edges.
	backend.lb_add_phi_incoming(phi, third, c(p, 30))
	backend.lb_add_phi_incoming(phi, lhs.else_edge, c(p, 11))
	backend.lb_add_phi_incoming(phi, rhs_branch.else_edge, c(p, 20))
	bias := backend.lb_create_phi(p, "bias", checker.t_i64)
	backend.lb_add_phi_incoming(bias, lhs.else_edge, c(p, 0))
	backend.lb_add_phi_incoming(bias, rhs_branch.else_edge, c(p, 1))
	backend.lb_add_phi_incoming(bias, third, c(p, 2))
	ret(p, op(p, .Add, phi.value, op(p, .Add, load(p, local), bias.value)))
}

build_late :: proc(p: ^P, x: V) {
	late, resume, dead :=
		create(p, "late"), create(p, "resume"), create(p, "dead")
	local := backend.lb_add_local(p, "resume", checker.t_i64, zeroed = true)
	jump(p, resume)
	start(p, resume)
	store(p, local, x)
	start(p, late)
	ret(p, load(p, local))
	start(p, dead)
	store(p, local, c(p, -99))
	backend.lb_emit_call(p, 55, {x}, nil)
	jump(p, late)
	start(p, resume)
	jump(p, late)
}

build_cancel :: proc(p: ^P, x: V) {
	even_constant, dead1, kept, dead2 :=
		create(p, "const.even"),
		create(p, "dead1"),
		create(p, "kept"),
		create(p, "dead2")
	odd, even := create(p, "odd"), create(p, "even")
	branch(p, c(p, 2), dead1, even_constant)
	start(p, dead1)
	ret(p, c(p, -1))
	start(p, even_constant)
	discard := branch(p, cmp(p, .Eq, x, c(p, 0)), kept, dead2)
	backend.lb_keep_if_arm(discard, true)
	start(p, dead2)
	ret(p, c(p, -2))
	start(p, kept)
	branch(p, x, odd, even)
	start(p, odd)
	ret(p, c(p, 21))
	start(p, even)
	ret(p, c(p, 22))
}

build_dissolve :: proc(p: ^P, x: V) {
	head := create(p, "for.loop", is_loop = true)
	jump(p, head)
	start(p, head)
	ret(p, x)
}

build_loop_phi :: proc(p: ^P, n: V) {
	head, body, done :=
		create(p, "scan-loop", is_loop = true),
		create(p, "body"),
		create(p, "done")
	odd, even := create(p, "continue.odd"), create(p, "continue.even")
	entry := jump(p, head)
	start(p, head)
	i := backend.lb_create_phi(p, "i", checker.t_i64)
	backend.lb_add_phi_incoming(i, entry, c(p, 0))
	branch(p, cmp(p, .Lt, i.value, n), body, done)

	start(p, body)
	branch(p, i.value, odd, even)
	start(p, odd)
	inc := op(p, .Add, i.value, c(p, 2))
	backend.lb_add_phi_incoming(i, jump(p, head), inc)
	start(p, even)
	inc = op(p, .Add, i.value, c(p, 1))
	backend.lb_add_phi_incoming(i, jump(p, head), inc)
	start(p, done)
	ret(p, i.value)
}

build_callee :: proc(p: ^P, x: V) {
	ret(p, op(p, .Add, op(p, .Mul, x, c(p, 2)), c(p, 1)))
}

build_call :: proc(p: ^P, x: V) {
	narrow := backend.lb_emit_conv(p, x, checker.t_i8)
	local := backend.lb_add_local(p, "scalar", checker.t_i8)
	store(p, local, narrow)
	wide := backend.lb_emit_conv(p, load(p, local), checker.t_i64)
	value := backend.lb_emit_call(p, 1, {wide}, checker.t_i64)
	ret(p, value)
}

build_float :: proc(p: ^P, x: V) {
	value := backend.lb_emit_conv(p, x, checker.t_f32)
	k := backend.lb_const_float(p, checker.t_f32, 1.5)
	local := backend.lb_add_local(p, "float", checker.t_f32)
	store(p, local, op(p, .Mul, k, value))
	ret(p, backend.lb_emit_conv(p, load(p, local), checker.t_i64))
}

build_infinite :: proc(p: ^P, _: V) {
	head := create(p, "loop", is_loop = true)
	jump(p, head)
	start(p, head)
	jump(p, head)
}

package backend

import "../checker"
import "../vendored/odin-son/utils/arna"
import "core:fmt"
import "core:os"
import "core:strings"

lb_emit_c_scalar_call :: proc(
	p: ^lbProcedure,
	name: string,
	args: []lbValue,
	result: ^Type,
) -> lbValue {
	m := p.module
	if found := checker.string_map_get(&m.members, name); found != nil {
		assert(found.kind == .Proc)
		return lb_emit_call(
			p,
			found.id,
			args,
			result,
			m.elf_procs[found.id].binding == .Undefined,
		)
	}

	types: [3]^Type
	assert(len(args) <= len(types))
	for arg, i in args {
		types[i] = arg.type
	}
	type := checker.alloc_type_proc_from_types(
		&types[0],
		u32(len(args)),
		result,
		false,
		checker.ProcCC_CDecl,
	)
	id := u32(len(m.elf_procs))
	append(&m.elf_procs, Elf_Proc{name = name, binding = .Undefined})
	lb_add_member(m, name, {.Proc, id, type})
	return lb_emit_call(p, id, args, result, imported = true)
}

build_object :: proc(
	c: ^checker.Checker,
	path: string,
	plain_atomics, unsupported_error: bool,
	odin_swiftself := false,
) -> bool {
	arna.init_scratch(64 * 1024 * 1024)
	defer arna.deinit_scratch()

	gen := lbGenerator {
		plain_atomics     = plain_atomics,
		unsupported_error = unsupported_error,
		odin_swiftself    = odin_swiftself,
	}
	if !lb_init_generator(&gen, c) {
		return false
	}
	m := &gen.default_module

	if !lb_generate_code(&gen) {
		return false
	}
	object := emit_elf(m.elf_procs[:], m.elf_data[:])
	dir := path[:strings.last_index_byte(path, '/') + 1]
	if dir == "" do dir = "."
	staging, dir_err := os.make_directory_temp(
		dir,
		".odinc2-obj-*",
		context.allocator,
	)
	if dir_err != nil {
		fmt.eprintf("Could not stage %s: %v\n", path, dir_err)
		return false
	}
	defer os.remove(staging)
	temp := strings.concatenate({staging, "/output.o"})
	defer os.remove(temp)
	if err := os.write_entire_file(temp, object); err != nil {
		fmt.eprintf("Could not write %s: %v\n", path, err)
		return false
	}
	if err := os.rename(temp, path); err != nil {
		fmt.eprintf("Could not replace %s: %v\n", path, err)
		return false
	}
	return true
}

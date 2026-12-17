package backend

import "../checker"
import "../vendored/odin-son/bac"
import "../vendored/odin-son/utils/arna"
import "core:fmt"
import "core:os"
import "core:reflect"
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

// Developer aid: lower procedures whose name contains one of these first, and
// with dev_only_procs stop once they are lowered.
dev_first_procs: []string
dev_only_procs: bool
dev_inline: bool
// Comma-separated bac pass names, or "none", replacing the default pass set.
dev_opt: string

lb_dev_first_matches :: proc(name: string) -> bool {
	for s in dev_first_procs do if strings.contains(name, s) do return true
	return false
}

build_object :: proc(
	c: ^checker.Checker,
	path: string,
	plain_atomics, unsupported_error: bool,
	odin_swiftself := false,
) -> bool {
	arna.init_scratch(1 << 30)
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
	if dev_opt != "" {
		flags, ok := lb_parse_opt_flags(dev_opt)
		if !ok {
			fmt.eprintfln("odinc2: -dev-opt:%s is not a list of %v names or none", dev_opt, typeid_of(bac.Opt_Flag))
			return false
		}
		m.abi_opt_flags = flags
	}
	if dev_inline do m.abi_opt_flags |= {.Inline}
	if .Inline in m.abi_opt_flags do m.inline_procs.allocator = m.allocator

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

lb_parse_opt_flags :: proc(list: string) -> (flags: bac.Opt_Flags, ok: bool) {
	if list == "none" do return {}, true
	list := list
	for name in strings.split_iterator(&list, ",") {
		flags += {reflect.enum_from_name(bac.Opt_Flag, name) or_return}
	}
	return flags, true
}

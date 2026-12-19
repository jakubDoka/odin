package backend

import "../checker"
import "../vendored/odin-son/bac"
import "../vendored/odin-son/utils/arna"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"
import jobs "../pool"
import "core:time"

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
	thread_count: int,
	odin_swiftself := false,
) -> bool {
	begin := time.tick_now()
	count := jobs.thread_count(thread_count) or_return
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
	pool: lbBackendPool
	_, pool.profile = os.lookup_env("ODINC2_BACKEND_STATS", context.allocator)
	m.backend_pool = &pool
	m.body_results.allocator = m.allocator
	lb_backend_start(&pool, count)
	defer lb_backend_destroy(&pool)
	defer if pool.profile do lb_report_backend_timing(&pool, time.tick_since(begin))

	if !lb_generate_code(&gen) {
		return false
	}
	elf_begin: time.Tick
	if pool.profile do elf_begin = time.tick_now()
	defer if pool.profile do pool.timing.elf = time.tick_since(elf_begin)
	write := lbWriteObject{m = m, path = path}
	jobs.serial(pool.threads, lb_write_object, &write)
	return write.ok
}

lb_report_backend_timing :: proc(pool: ^lbBackendPool, elapsed: time.Duration) {
	t := pool.timing
	idle: time.Duration
	for &worker in pool.workers do idle += worker.lowering_idle
	ms :: time.duration_milliseconds
	fmt.eprintf(
		"odinc2 backend: total_ms=%.2f lower_ms=%.2f serial_tail_ms=%.2f producer_work_ms=%.2f producer_tasks=%d tail_join_ms=%.2f commit_ms=%.2f graph_ms=%.2f inline_ms=%.2f emit_ms=%.2f elf_ms=%.2f worker_idle_ms=%.2f queue_mean=%.2f queue_max=%d queue_capacity=%d bodies_created=%d largest_ready_ms=%.2f scc_done_ms=%.2f largest=%s\n",
		ms(elapsed), ms(t.lowering), ms(t.serial_tail), ms(t.producer_wait), t.producer_tasks, ms(t.tail_join),
		ms(t.commit), ms(t.call_graph), ms(t.inline), ms(t.emission), ms(t.elf), ms(idle),
		f64(t.queued_sum) / f64(max(1, t.submissions)), t.queued_max, len(pool.queue),
		t.bodies_created, ms(t.largest_ready), ms(t.scc_done), t.largest_name,
	)
	if t.emission_longest > 0 {
		fmt.eprintf(
			"odinc2 backend emission: worker_ms=%.2f longest_ms=%.2f longest=%s\n",
			ms(t.emission_worker_time), ms(t.emission_longest), t.emission_longest_name,
		)
	}
}

lb_parse_opt_flags :: proc(list: string) -> (flags: bac.Opt_Flags, ok: bool) {
	if list == "none" do return {}, true
	list := list
	for name in strings.split_iterator(&list, ",") {
		flags += {reflect.enum_from_name(bac.Opt_Flag, name) or_return}
	}
	return flags, true
}

lbWriteObject :: struct {
	m:    ^lbModule,
	path: string,
	ok:   bool,
}

lb_write_object :: proc(_: int, data: rawptr) {
	write := (^lbWriteObject)(data)
	m, path := write.m, write.path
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
		return
	}
	defer os.remove(staging)
	temp := strings.concatenate({staging, "/output.o"})
	defer os.remove(temp)
	if err := os.write_entire_file(temp, object); err != nil {
		fmt.eprintf("Could not write %s: %v\n", path, err)
		return
	}
	if err := os.rename(temp, path); err != nil {
		fmt.eprintf("Could not replace %s: %v\n", path, err)
		return
	}
	write.ok = true
}

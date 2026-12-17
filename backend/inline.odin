package backend

import "../checker"
import "../vendored/odin-son/bac"
import "../vendored/odin-son/bac/amd64"
import "../vendored/odin-son/bac/ssa"
import "../vendored/odin-son/utils/arna"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"

lbInlineProc :: struct {
	stencil:    bac.Stencil,
	params:     []bac.Param_Spec,
	ccid:       u32,
	candidate:  bool,
	inlining:   checker.ProcInlining,
	call_hints: map[u32]checker.ProcInlining,
}

LB_INLINE_DEFERRED_OPTS :: bac.Opt_Flags{.Mem_Opt}

lb_save_inline_proc :: proc(p: ^lbProcedure) {
	m := p.module
	id := p.value.id
	assert(m.elf_procs[id].binding != .Undefined)
	resize(&m.inline_procs, len(m.elf_procs))
	saved := &m.inline_procs[id]
	assert(len(saved.stencil.mem) == 0)

	saved.stencil = lb_compact_stencil(&p.ir, m.allocator)
	saved.params = slice.clone(p.params, m.allocator)
	saved.ccid = p.abi_function_type.ccid
	saved.call_hints = p.abi_body.inline_hints
	saved.candidate =
		saved.ccid == amd64.AMD64_SYSTEMV_CC && !checker.base_type(p.type).Proc.c_vararg
	if e := p.entity; e != nil {
		if e.flags & checker.EntityFlag_Cold != 0 do saved.candidate = false
		// Implicit backend calls do not resolve hints through the call expression.
		if decl := e.decl_info; decl != nil && decl.proc_lit != nil {
			assert(decl.proc_lit.kind == checker.Ast_ProcLit)
			saved.inlining = decl.proc_lit.ProcLit.inlining
		}
	}
}

lb_compact_stencil :: proc(ir: ^bac.Proc, allocator: mem.Allocator) -> bac.Stencil {
	bac.compact(ir)
	stencil := bac.get_stencil(ir)
	stencil.mem = slice.clone(stencil.mem, allocator)
	return stencil
}

lb_mount_writable_stencil :: proc(body: ^lbAbiBodyStorage, stencil: bac.Stencil) -> bac.Proc {
	ir := bac.Proc{node_spec = &ssa.SPEC, mem = &body.graph, temps = &body.temps}
	bac.mount_stencil(&ir, stencil)
	return ir
}

lb_inline_and_optimize :: proc(m: ^lbModule) {
	context.allocator, _ = arna.scrath(m.allocator)
	count := len(m.elf_procs)
	resize(&m.inline_procs, count)

	Component :: struct {
		members: []u32,
		pending: int,
	}
	Visit :: struct {
		index, lowlink: int,
		component:     int,
		on_stack:      bool,
	}
	Call_Graph :: struct {
		calls:       [][]bac.Sym_Ref,
		callers:     [][dynamic]u32,
		visits:      []Visit,
		components:  [dynamic]Component,
		stack:       [dynamic]u32,
		next_index:  int,
	}
	graph := Call_Graph{
		calls      = make([][]bac.Sym_Ref, count),
		callers    = make([][dynamic]u32, count),
		visits     = make([]Visit, count),
		components = make([dynamic]Component, 0, count, context.allocator),
		stack      = make([dynamic]u32, 0, count, context.allocator),
	}

	stencil_count, stencil_bytes: int
	for saved, id in m.inline_procs {
		if len(saved.stencil.mem) == 0 do continue
		stencil_count += 1
		stencil_bytes += len(saved.stencil.mem)

		slot: arna.Allocator
		ir := bac.Proc{node_spec = &ssa.SPEC, mem = &slot}
		bac.mount_stencil(&ir, saved.stencil)
		sym, sym_count := bac.get_sym_count(&ir)
		// Inlining mutates the symbol outputs, so save the original call sites.
		calls := make([]bac.Sym_Ref, sym_count)
		for i := sym_count; ref in bac.sym_iter_next(&ir, sym, &i) {
			assert(ref.type == .Func && int(ref.id) < count)
			calls[i] = ref
			graph.callers[ref.id].allocator = context.allocator
			append(&graph.callers[ref.id], u32(id))
		}
		slice.sort_by(calls, proc(a, b: bac.Sym_Ref) -> bool {
			if a.id != b.id do return a.id < b.id
			return a.node < b.node
		})
		graph.calls[id] = calls
	}

	for visit, id in graph.visits {
		if visit.index == 0 do strong_connect(&graph, u32(id))
	}

	order := make([dynamic]int, 0, len(graph.components), context.allocator)
	for &component, id in graph.components {
		for member in component.members {
			for caller in graph.callers[member] {
				caller_component := graph.visits[caller].component
				if caller_component != id do graph.components[caller_component].pending += 1
			}
		}
	}
	for component, id in graph.components {
		if component.pending == 0 do append(&order, id)
	}
	for i := 0; i < len(order); i += 1 {
		id := order[i]
		for member in graph.components[id].members {
			for caller in graph.callers[member] {
				caller_component := graph.visits[caller].component
				if caller_component == id do continue
				pending := &graph.components[caller_component].pending
				pending^ -= 1
				if pending^ == 0 do append(&order, caller_component)
			}
		}
	}
	assert(len(order) == len(graph.components))

	remaining := make([]int, count)
	for callers, id in graph.callers do remaining[id] = len(callers)
	peak_stencil_bytes := stencil_bytes
	inline_count := 0
	for component in order {
		for id in graph.components[component].members {
			if len(graph.calls[id]) == 0 do continue
			caller := &m.inline_procs[id]
			caller_weight := lb_inline_weight_category(caller.stencil.weight)
			body: lbAbiBodyStorage
			lb_abi_init_body_storage(&body)
			defer lb_abi_destroy_body_storage(&body)
			ir := lb_mount_writable_stencil(&body, caller.stencil)

			changed := false
			for ref in graph.calls[id] {
				callee := &m.inline_procs[ref.id]
				if !callee.candidate || graph.visits[ref.id].component == component do continue
				hint := caller.call_hints[ref.id]
				if hint == checker.ProcInlining_no_inline ||
				   callee.inlining == checker.ProcInlining_no_inline {
					continue
				}

				forced := hint == checker.ProcInlining_inline ||
				          callee.inlining == checker.ProcInlining_inline
				if !forced {
					if callee.stencil.weight > 1000 do continue
					callee_weight := lb_inline_weight_category(callee.stencil.weight * remaining[ref.id])
					if !lb_inline_weight_can_merge(caller_weight, callee_weight) &&
					   remaining[ref.id] > 1 {
						continue
					}
				}

				node := bac.get_node(&ir, ref.node)
				if node.rtype == bac.DEAD_NODE_KIND do continue
				// An earlier callee in this caller can end in a trap, which leaves the
				// calls after it without control until the caller is optimized.
				if bac.get_inputs(&ir, ref.node)[0] == 0 do continue
				assert(node.itype == .Call && len(callee.stencil.mem) != 0)
				ssa.inline_call(&ir, ref.node, callee.stencil)
				assert(remaining[ref.id] > 0)
				remaining[ref.id] -= 1
				inline_count += 1
				changed = true
			}
			if changed {
				lb_optimize_graph(&ir)
				stencil_bytes -= len(caller.stencil.mem)
				delete(caller.stencil.mem, m.allocator)
				caller.stencil = lb_compact_stencil(&ir, m.allocator)
				stencil_bytes += len(caller.stencil.mem)
				peak_stencil_bytes = max(peak_stencil_bytes, stencil_bytes)
			}
		}
	}

	for saved, id in m.inline_procs {
		if len(saved.stencil.mem) == 0 do continue
		body: lbAbiBodyStorage
		lb_abi_init_body_storage(&body)
		defer lb_abi_destroy_body_storage(&body)
		ft := lbFunctionType{ccid = saved.ccid}
		p := lbProcedure{
			ir        = lb_mount_writable_stencil(&body, saved.stencil),
			allocator = arna.allocator(&body.meta),
			params    = saved.params,
			finished  = true,
			metadata  = {
				module            = m,
				name              = m.elf_procs[id].name,
				value             = {.Proc, u32(id), nil},
				abi_function_type = &ft,
			},
		}
		if m.abi_opt_flags & LB_INLINE_DEFERRED_OPTS != {} {
			p.ir.opt_flags = m.abi_opt_flags - {.Inline}
			lb_optimize_graph(&p.ir)
		}
		lb_abi_emit_body(&p)
	}

	if dev_inline {
		if _, enabled := os.lookup_env("ODINC2_INLINE_STATS", context.allocator); enabled {
			fmt.eprintf(
				"odinc2 inline: call sites inlined: %d; procedures with stencils: %d; procedures dropped: 0; peak stencil bytes: %d\n",
				inline_count,
				stencil_count,
				peak_stencil_bytes,
			)
		}
	}

	strong_connect :: proc(graph: ^Call_Graph, id: u32) {
		stack_mark := len(graph.stack)
		graph.next_index += 1
		visit := &graph.visits[id]
		visit.index = graph.next_index
		visit.lowlink = graph.next_index
		visit.on_stack = true
		append(&graph.stack, id)

		for ref in graph.calls[id] {
			callee := &graph.visits[ref.id]
			if callee.index == 0 {
				strong_connect(graph, ref.id)
				visit.lowlink = min(visit.lowlink, callee.lowlink)
			} else if callee.on_stack {
				visit.lowlink = min(visit.lowlink, callee.index)
			}
		}

		if visit.lowlink == visit.index {
			for member in graph.stack[stack_mark:] {
				graph.visits[member].component = len(graph.components)
				graph.visits[member].on_stack = false
			}
			append(&graph.components, Component{members = slice.clone(graph.stack[stack_mark:])})
			resize(&graph.stack, stack_mark)
		}
	}
}

lbInlineWeightCategory :: enum {
	Light,
	Light_Medium,
	Medium,
	Medium_Heavy,
	Heavy,
}

lb_inline_weight_category :: proc(weight: int) -> lbInlineWeightCategory {
	switch weight {
	case 0 ..< 10:
		return .Light
	case 10 ..< 30:
		return .Light_Medium
	case 30 ..< 50:
		return .Medium
	case 50 ..< 100:
		return .Medium_Heavy
	case:
		return .Heavy
	}
}

lb_inline_weight_can_merge :: proc(caller, callee: lbInlineWeightCategory) -> bool {
	if caller < .Medium && callee > .Medium do return false
	return callee < .Medium || (caller == callee && caller == .Medium)
}

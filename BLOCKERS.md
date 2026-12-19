# `bac` blockers

No `bac` limitation blocked the B1 smoke suite. The following limitations
were confirmed during B6.

| Limitation | Observed in the corpus | Backend workaround |
|---|---|---|
| Fixed in bac: `bac.compact` shifted the graph arena's base pointer without moving its commit and reserve marks, so it wrote beyond the committed pages. The marks now move with the base. | `hello`, while compiling `runtime::write_write_type` | None; the backend compacts after the target peepholes, as bac's frontend does. |
| Fixed in bac: register allocation indexed phi inputs with `i8`, so an input index of 129 or greater wrapped. The index and the `in_place_slot`/`input_start` metadata are now wide, and the region merge cap is gone. | `hello`, on a scalar return phi with 151 inputs | None; the stack-slot lowering of large joins was removed. |
| Fixed in bac: the SSA store peephole removed an initializing store when one memory successor overwrote it and another still needed it. It now removes a store only when every memory successor overwrites it or is the single non-aliasing store it continues along. | `markdown/wasm_if_loop_in_then` returned exit 7 instead of 139. | None. |
| Fixed in bac: the interference graph of coloring register allocation was a live-range-squared bit matrix; for `bac_regalloc::regalloc_round` with `Mem_Opt` its allocation failed silently and all interference edges were dropped. It is now a deduplicated edge list. | Stage 1 built with `Mem_Opt` crashed compiling `hello`. | None. |
| Fixed in bac: a range that failed to color only because the round ran out of stack slots was split at every definition and use, while the slot mask only doubled per round, so splits of splits grew geometrically (about 117k live ranges). Such ranges are no longer split, and the next round asks for enough slots for the round's peak liveness. | `bac_regalloc::regalloc_round` with `Mem_Opt`. | None. With `memopt2` the per-procedure scratch arenas peak at 70 MiB with inlining, so they reserve 1 GiB again. |
| Fixed in bac: the loop tree builder attributed an exit found inside an inner loop only to that inner loop, so the enclosing loop stayed infinite or took a finished sibling as parent; GCM's push-down of loop phi back-edge values ignored anti-dependences; loop rotation asserted when a moved node became identical to one in the header; the rotation's backward use walk was exponential in the joins between loop exit and use. | Nested loops with `Loop_Opt`; `slice.sort` on `[]u64` with `Mem_Opt` and `Loop_Opt`; `checker::check_value_decl_stmt` with inlining. | None. |
| Fixed in bac: inlining took the first output of a stack-argument `Local` as its address, and inlined unreachable calls by cloning a second entry. | `-dev-inline`: seven-argument `"c"` procedure; `slice.sort` on `[]u32`. | None. |
| Fixed in bac: `Mem_Opt` walked the memory paths of a split one after another, each starting from the previous path's end scope, so one path's loop state leaked into the next; it also asserted when first run on loops `Loop_Opt` had rotated. Each path now starts from the split's scope, and the merge takes only the slots a path stored to. The memory peephole also left a merge with no inputs when every input was an untouched thread. | `-dev-inline` with `Mem_Opt`: `bac_wasm::pre_regalloc_hook.collect_meta`; `runtime::default_hasher_fixed`. | None. |
| Fixed in bac: the old `Mem_Opt` could not run again on a graph into which `Mem_Opt`'d callees were inlined (a load from a branch reached code that branch does not dominate); `memopt2` replaced it. Callees that reach inlining already promoted then exposed three more bugs: inlining wired a loop phi's backedge before the phi was projected when its users sit behind a sibling's backedge; the region peephole iterated a region's outputs while trimming one phi deleted its siblings; the `If` peephole registered its trigger only on dominating conditions, so a dominating `If` that came within its five-step walk when a diamond below it collapsed was never revisited. | `-dev-inline` with `Mem_Opt` before and after inlining: a map lookup program (`gcm.odin:958`); `p, q = q, p * q + 1` in an inlined loop; `math_big::internal_int_decr`; `bac::compute_lca`, and without inlining `if c {...} else {if c {...}; f(); if c {...}}`. | None; procedures are fully optimised before their stencil is saved and again after inlining, as bac's frontend does. |
| `ssa.add_store` drops the control input of stores to stack and global addresses. When such stores are anchored only by a block's memory phi with identical inputs, the phi folds, the region merges into its successor, and scheduling hoists the stores above the branch that guarded them. | `checker::check_proc_group_decl` in the self-compile, through a multi-value `case 2, 3:` body, once locals became per-variable `Local`s. | Create stores with `bac.add_store` and the block's control, including the ABI argument and result pieces (`lb_abi_store_part`). |
| amd64 `V128 → I16` `Simd_Reduce_Add_Bisect` drops lanes 6 and 7. The second shuffle reads the original input instead of the partial sums. | `markdown/exhaustive_simd_accs` exercises the frontend's alternative 16-bit reduction path. | Reduce integer lanes at their original width in the frontend. |

### Direct reproductions

Save this program as `repro/main.odin` in a scratch directory with `bac` and
`utils` symlinked alongside `repro`. Use the pinned Odin compiler:

```bash
timeout -k 5s 300s odin build repro -debug -out:reproduce
timeout -k 5s 300s ./reproduce compact
timeout -k 5s 300s ./reproduce wide-phi
timeout -k 5s 300s ./reproduce fork
```

All three cases now exit 0. They reproduced limitations marked fixed above:
`compact` terminated with SIGSEGV in `bac.shallow_clone`, `wide-phi` hit the
register allocator's `i8` input index, and `fork` showed the store peephole
dropping the `yes` branch's dependency on the initialization of `x`. None of the cases imports
`odinc2`.

```odin
package repro

import "../bac"
import "../bac/ssa"
import "../utils/arna"
import "core:os"

main :: proc() {
	arna.init_scratch(64 * 1024 * 1024)
	defer arna.deinit_scratch()
	graph: arna.Allocator
	assert(arna.init(&graph, 64 * 1024 * 1024) == nil)
	reserved := graph
	defer arna.destroy(&reserved)
	p: bac.Proc
	memory := ssa.start_proc(&p, &graph, &arna.scratch)
	if os.args[1] == "compact" {
		ssa.merge_return(&p, {p.entry, memory})
		arna.alloc(&graph, graph.commited - graph.pos - 8, 1)
		bac.compact(&p)
		return
	}

	gen: ssa.Param_Gen
	loaded_memory, arg := ssa.arg_gen_next(
		&p, memory, &gen, "x", {dt = {.I64}, scalar = true},
	)
	params := ssa.arg_gen_finalize(&p, &gen)
	if os.args[1] == "fork" {
		x, y := aligned_slot(&p, memory), aligned_slot(&p, memory)
		seven := bac.add_c_int(&p, "seven", .I64, 7)
		initial := ssa.add_store(&p, "initial", p.entry, loaded_memory, x, seven)
		branch := bac.add_if(&p, "if", p.entry, arg)
		yes := bac.add_then(&p, "then", branch)
		no := bac.add_else(&p, "else", branch)
		nine := bac.add_c_int(&p, "nine", .I64, 9)
		no_mem := ssa.add_store(&p, "overwrite x", no, initial, x, nine)
		yes_mem := ssa.add_store(&p, "write y", yes, initial, y, arg)
		join := bac.add_region(&p, "join", {yes, no})
		final := bac.add_phi(&p, "memory", .Mem, join, yes_mem, no_mem)
		ret := ssa.add_load(&p, "read x", .I64, join, final, x)
		ssa.merge_return(&p, {join, final, ret})
		ssa.opt({&p, {}})
		assert(bac.get_inputs(&p, yes_mem)[1] == initial, "dropped a live store")
		return
	}

	edges: [130]bac.Node_ID
	inputs: [131]bac.Node_ID
	ctrl := p.entry
	for i in 0 ..< len(edges) - 1 {
		val := bac.add_c_int(&p, "case", .I64, i64(i))
		eq := bac.add_bin_op(&p, "test", .Eq, .I8, arg, val)
		branch := bac.add_if(&p, "if", ctrl, eq)
		edges[i] = bac.add_then(&p, "match", branch)
		ctrl = bac.add_else(&p, "next", branch)
		inputs[i + 1] = val
	}
	edges[len(edges) - 1] = ctrl
	inputs[len(edges)] = bac.add_c_int(&p, "default", .I64, -1)
	region := bac.add_region(&p, "join", edges[:])
	inputs[0] = region
	phi := bac.add_raw(&p, "wide.phi", u16(bac.Node_Type.Phi), .I64, inputs[:])
	ssa.merge_return(&p, {region, loaded_memory, phi})

	arenas: [6]arna.Allocator
	for &arena in arenas do assert(arna.init(&arena, 1024 * 1024) == nil)
	defer {for &arena in arenas do arna.destroy(&arena)}
	ssa.compile({
		prc = &p,
		param_specs = params,
		regalloc_mode = .with_coloring,
		buf = {&arenas[0], &arenas[1], &arenas[2], &arenas[3], &arenas[4], &arenas[5]},
	})
}

aligned_slot :: proc(p: ^bac.Proc, memory: bac.Node_ID) -> bac.Node_ID {
	local := bac.add_local(p, "slot", memory)
	bac.set_local_size(p, local, 15)
	addr := bac.add_local_addr(p, "address", local)
	pad := bac.add_c_int(p, "padding", .I64, 7)
	mask := bac.add_c_int(p, "alignment mask", .I64, -8)
	top := bac.add_bin_op(p, "padded address", .Add, .I64, addr, pad)
	return bac.add_bin_op(p, "aligned address", .And, .I64, top, mask)
}
```

### amd64 16-bit vector reduction

Replace `repro/main.odin` in the scratch directory with this program. Build
as above and run `timeout -k 5s 300s ./reproduce`. The expected sum is `0xff`
and the emitted procedure returns `0x3f`.

```odin
package repro

import "../bac"
import "../bac/ssa"
import "../utils/arna"
import "core:mem/virtual"

@(align = 4096)
buffers: [4][64 * 1024]u8

Vec :: #simd[8]u16

main :: proc() {
	temps := arna.Temps{
		arna.init_from_buffer(buffers[0][:]),
		arna.init_from_buffer(buffers[1][:]),
	}
	graph := arna.init_from_buffer(buffers[2][:])
	code := arna.init_from_buffer(buffers[3][:])
	p: bac.Proc
	memory := ssa.start_proc(&p, &graph, &temps)
	args: ssa.Param_Gen
	stack, vec := ssa.arg_gen_next(&p, memory, &args, "vec", {dt = {.V128}, scalar = true})
	sum := bac.add_un_op(&p, "sum", .Simd_Reduce_Add_Bisect, .I16, vec, lane = .I16)
	ssa.merge_return(&p, {p.entry, stack, sum})
	ssa.compile({prc = &p, buf = {code = &code}, param_specs = ssa.arg_gen_finalize(&p, &args)})
	assert(virtual.protect(code.ptr, code.reserved, {.Read, .Execute}))
	run := transmute(proc "c" (_: Vec) -> u16)code.ptr
	assert(run(Vec{1, 2, 4, 8, 16, 32, 64, 128}) == 0xff)
}
```

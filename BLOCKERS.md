# `bac` blockers

No `bac` limitation blocked the B1 smoke suite. The following limitations
were confirmed during B6.

| Limitation | Observed in the corpus | Backend workaround |
|---|---|---|
| `bac.compact` can write beyond the committed pages of the graph arena after shifting its base pointer. | `hello`, while compiling `runtime::write_write_type` | Emit from the un-compacted graph. The backend frees the graph after emission. |
| Register allocation indexes phi inputs with `i8`; an input index of 129 or greater can wrap negative and fail the mask lookup at `bac/regalloc/regalloc.odin:1760`. | `hello`, on a scalar return phi with 151 inputs | Lower large value joins through stack slots before optimization. |
| The SSA store peephole can remove an initializing store when one memory successor overwrites it and another still needs it. | `markdown/wasm_if_loop_in_then` returned exit 7 instead of 139 before the workaround. | Emit typed scalar zero initialization as a byte fill. This covers the observed case; other stores can still reach the faulty peephole. |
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

`compact` terminates with SIGSEGV in `bac.shallow_clone`; `wide-phi` terminates
with SIGILL after the register allocator assertion. `fork` reaches the
reproduction's assertion because the `yes` branch's store no longer depends
on the initialization of `x`, although the load after the join reads `x`.
None of the cases imports `odinc2`.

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

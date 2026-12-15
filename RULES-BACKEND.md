# Backend translation rules

Follow `RULES.md` and the M2 decisions in `PLAM.md`. Use the pinned C++ ranges
in `backend-manifest.json` and the checked Odin signatures. Preserve identifiers,
comments, diagnostics, evaluation order, and memory effects.

## Values and layout

- `lbValue.node` is an SSA value in the current `lbProcedure`. A scalar pointer
  is a scalar value; `is_address` marks memory holding an aggregate value.
  `lbAddr` represents an assignable location, including the tagged address
  variants. Its `type` is the pointee type. `lb_emit_load` accepts an
  `lbAddr`; use `lb_emit_load_ptr` for the upstream pointer-value form.
- `lb_load_address` recovers the original lvalue of a load for by-reference
  bindings. Keep the original address even when a value needs its own
  aggregate snapshot. A computed scalar has no load address.
- A `bac.Node_ID` must not outlive its procedure or be used in another graph.
  Module-wide references use `lbSymbol` and are materialized by the consuming
  procedure. Register module symbols with `lb_add_entity_symbol` and
  procedure-local values with `lb_add_entity_local`. Static content and
  symbol addends belong to the E6 data path.
- Replace `lb_type`, LLVM size/alignment queries, and lowered field indices
  with `checker.type_size_of`, `checker.type_align_of`, `checker.type_offset_of`,
  and Odin field indices. Use the typed address helper where an upstream case
  needs an explicit representation offset.
- Preserve aggregate value semantics. If later side effects can mutate the
  source, snapshot at the value's evaluation point. Merge aggregate branch
  results through shared storage written on the corresponding live edges;
  B1 value phis take scalars. Request the aggregate allocation or copy
  primitive if it is missing rather than re-reading the original storage.

## Control flow and LLVM calls

- Use the B1 block adapter. Pass `is_loop = true` for actual headers;
  the old `lb_create_block` boolean meant LLVM `append` and does not carry
  over. Creation captures the current source scope and depth. A started
  block can receive a late edge or be resumed. An unconditional jump clears
  `p.current`; a conditional branch retains its terminated block.
- Register phi inputs using the returned `^lbEdge`, with the value belonging
  to that edge. The adapter seals reachability, backedges, and phis before
  optimization. Do not synthesize `Jump` or `Always` nodes.
- Replace a direct `LLVM*` call with a named typed shim primitive. If none
  expresses the operation, record the source site, required semantics, and
  caller, then request the primitive. Do not invent a local lowering or
  query generated machine code as a substitute.
- Use `lb_emit_call_value` for upstream calls through a typed callee.
  `lb_emit_call` is the B1 direct-symbol primitive.
- Replace LLVM constant introspection with the typed constant/relocation
  representation. Keep the distinction between an immediate value, a
  relocatable address, and a dynamic value. Preserve constant-branch behavior
  when it avoids evaluating an untaken arm.
- Drop optimizer attributes, LLVM metadata, debug-only behavior, and
  LLVM pass hooks. Preserve underlying language and ABI effects such as
  `byval`, alignment, register extension, and source locations exposed
  to Odin code.

## Handoff

- Keep full procedures in translation fragments. Record direct shim
  dependencies, genuine fallthroughs, and any behavior not exercised by
  the smoke case. Retain the C++ body comments at their translated sites.
- Use isolated scratch trees. Format with `odinc2/odinfmt.json`, check the
  backend package, and exercise the native path when the phase calls for it.
- If an operation cannot be emulated correctly within M2, use the E7
  policy. Record a `bac` limitation in `BLOCKERS.md` only after a minimal
  `bac`-only reproduction. Do not modify `bac/`.

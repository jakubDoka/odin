# odinc2: port of the Odin type checker to Odin

Status: Phases 0–5 passed. M1 is complete.
Decisions `D1`..`D8` are settled.
`Odin/` is already checked out at the pin.

## Goal

Milestone 1 (M1): `odinc2 check <pkg> -export-semantics:json -export-semantics-file:<path>`
writes a file byte-identical to the C++ compiler's, across the corpus in
Phase 0. That is the termination condition.

Diagnostics do not have to match the C++ compiler's. They have to be
reasonable: a program the oracle rejects is rejected, syntax errors from
`core:odin/parser` are reported with file and position, and nothing is
silently accepted or crashes.

Not in M1, and not to be started: any backend work (LLVM or otherwise),
linker, `build`/`run`/`test`/`doc` commands, cache, bug report, bundling.

The port is a mechanical, line-by-line translation of the C++ in `Odin/src/`.
No redesign, no cleanup, no renaming beyond what the rulebook prescribes.
Diagnostic message text is never changed.

## Facts the plan rests on

Measured on `Odin/` at `709b1cf` (D1). Line counts are physical lines,
including comments and blanks. The checker subtotal counts the whole D7
source files and headers, including the deferred files; the M1 subtotal
excludes the deferred files. Both set aside the partial ports of `main.cpp`,
`parser.cpp` and `tokenizer.cpp`. The M1 subtotal also sets aside the asm
signature code retained from `check_asm.cpp`.

| Fact | Value |
|---|---|
| C++ in checker scope | 90,021 lines |
| C++ in M1 whole-file subtotal | 67,818 lines |
| `gb_internal` in checker scope | 1,570 definitions and 266 forward declarations; 1,147 definitions and 245 forward declarations in the M1 subtotal |
| Largest checker files | `check_expr` 15,540, `check_builtin` 9,318, `checker` 8,533, `types` 6,359, `check_type` 5,705 |
| Build flags | 136 registrations in `Odin/src/main.cpp:654-815`, including aliases and platform alternatives; 132 on Linux, 95 accepted by `check` |
| `goto` / switch fallthroughs | 54 `goto` statements; Clang `-Wimplicit-fallthrough` reports 24 unannotated transitions in the Linux checker build (23 in the M1 subtotal), counting macro expansions and excluding empty shared labels |
| Overloaded diagnostics | `error` and `syntax_error` take `Token`, `TokenPos`, or `Ast *`; `warning` takes `Token` or `Ast *` |
| Template declarations | 59: 27 `check_asm`, 8 `check_asm_cfg`, 11 `check_escape`, 10 `docs*`, and 3 `name_canonicalization.hpp` |
| LLVM dependencies | Default microarchitecture and target features use tables; `native` consults LLVM for host CPU/features. `LLVM_VERSION_MAJOR` controls target alignment (`Odin/src/build_settings.cpp:750-767`) and the Linux `no_plt` default (`Odin/src/build_settings.cpp:2071-2079`). |

Findings that constrain the design:

1. **The checker mutates the AST.** It writes `tav` on expressions,
   `Ident.entity`, and `scope` on several node kinds. It also builds and
   rewrites nodes and clones subtrees. `core:odin/ast` has no slots for the
   checker metadata.
2. **The C++ parser precomputes data the checker reads**: literal values
   (`exact_value_from_token`), interned identifier names, calling convention
   enums, proc tags copied onto body state flags.
3. **`Type`, `Entity`, `ExactValue`, `Ast` are kind-tagged raw unions**, and
   entities are re-kinded in place (11 direct assignments to `e->kind`).
   They must stay
   `struct { kind, using _: struct #raw_union {...} }`, not Odin tagged unions.
4. **The C++ checker has a partial single-threaded switch.**
   `-no-threaded-checker` runs the procedure-body check serially and
   disables threading in the atomic and escape passes. Other stages can
   still enqueue pool tasks; the flag does not remove the need for D6's queue.
5. **`core:odin/parser` lags the compiler** in a few places: proc suffix tags
   `#no_type_assert`, `#type_assert`, `#require_results` are dropped;
   `#branch_location` is not recognised; `#no_capture` parameters are
   rejected; some inline-asm operand forms are lossy. The unsupported
   suffix tags, `#branch_location` and `#no_capture` have no uses in
   `base`/`core`/`vendor`. `core:reflect` does use `#no_type_assert` as a
   statement prefix, which `core:odin/parser` handles.
6. **`base:builtin` and `base:intrinsics` are never parsed** by the C++
   compiler. `parse_setup_import_decl` returns early for the reserved names
    (`Odin/src/parser.cpp:7188-7194`) and the checker maps them to synthetic
    scopes (`Odin/src/checker.cpp:6219-6224`). The port does the same.
7. **An oracle exists**: `odin check -export-semantics:json`
   (`semantics_writer.cpp`, 850 lines) writes sorted, pointer-free output.
   At the pin, three runs each on empty `main` and `Odin/examples/demo`
   gave identical files (250 and 117,173 bytes respectively), including a
   run of each with `-thread-count:1 -no-threaded-checker`. All runs used
   `-target:linux_amd64 -no-escape-analysis -no-atomic-analysis -max-error-count:1000`.
   The export requires `-export-semantics-file:<path>` (`Odin/src/main.cpp:4547-4548`).

## Decisions (settled)

### D1. Toolchain pin

`Odin/` is checked out at `709b1cf` (2026-12-01), the commit of the installed
nightly (LLVM 20.1.8). The installed `odin` is the compiler for odinc2 and
the oracle; its `base`/`core` are the sources being checked, and its
`core:odin` is identical to the checkout's.

The installed `base` and `core` trees match the checkout recursively. The
pin has 166,817 lines in the top-level `.cpp` and `.hpp` files in `Odin/src/`.
Source counts and line references in this document use the pin.

A locally built debug oracle is optional but useful in Phase 5: comparing
against C++ in gdb is the cheapest way to find a divergence. The checkout's
build script auto-detects LLVM 17–22; system `llvm-config` reports 23.1.5.

### D2. AST: ported `Ast` plus a conversion pass

The `Ast` definitions from `parser.hpp` are ported 1:1. A new file converts
`core:odin/ast` into them (est. 1.5-1.9k lines). The checker stays
line-by-line and diffable against upstream; the C++ tokenizer and parser are
not ported.

About 1k lines of `parser.cpp` are still ported: package discovery, import
path resolution, file tags (`#+build`, `#+vet`, `#+feature`, `#+private`...),
filename target filtering, file-scope decl setup, literal to `ExactValue`
conversion.

Known losses, handled in the converter or deferred:

- syntax diagnostics only the C++ parser reports (see Goal)
- columns: C++ counts runes, core counts bytes (recompute in the converter)
- enum field doc comments

### D3. Parser gaps

Start with unmodified `core:odin/parser`. Only the converter and the package
driver import it, so switching to a patched copy later touches two files.
Patch (and upstream) when the corpus hits a gap.

### D4. Naming

C++ identifiers are kept verbatim (`TypeAndValue`, `Type_Struct`,
`Addressing_Value`, proc names unchanged). An Odin-style rename can be done
later by script.

### D5. Containers and utilities

Underlying types are Odin builtins and core libraries; the custom containers,
`gb.h`, libtommath and utf8proc are not ported.

| C++ | Odin |
|---|---|
| `Array<T>` / `Slice<T>` | `[dynamic]T` / `[]T` |
| `PtrMap`, `StringMap`, `PtrSet`, `StringSet` | `map` |
| `String` | `string` |
| `BigInt`, `BigRat` | `core:math/big` (`Int`, `Rat`) |
| mutexes, atomics, futex | `core:sync` |
| permanent / temporary allocator | arena as `context.allocator` / `context.temp_allocator` |
| paths, file IO | `core:path/filepath`, `core:os` |
| flags | `core:flags` (Odin style, including `-define:k=v` maps) |

C++ call names are kept where semantics are subtle (`map_get` returning a
pointer or nil, `ptr_set_update`, `multi_map_*`, `type_set_*`, `gb_string_*`,
MPSC queues) and implemented once in a shim file over the types above. Only
the trivial ones are rewritten directly (`array_add` to `append`, `.count` to
`len`, `for_array`).

`big_int_*` is a shim group over `core:math/big`: `BigInt :: big.Int`, and
`big_int.odin` implements the 33 `big_int_*` functions the checker uses plus
the 15 `mp_*` functions it calls directly (12 in the M1 whole-file subtotal).
`core:math/big` returns errors and
allocates from `context.allocator`; the shims assert on error. Its results
must match libtommath for decimal printing, `quo`/`rem`/`mod_mod` sign rules
and shifts of negative values; `big_int.odin` gets its own unit tests for
those before anything depends on it.

Maps that are iterated need an insertion-ordered shim: Odin map iteration
order is randomised.

### D6. Concurrency

Single-threaded in M1. `thread_pool_add_task` queues, `thread_pool_wait`
drains in FIFO order. Mutex and atomic calls are translated to real
`core:sync` calls so threading can be enabled later. The `wait_signal` and
`Entity.checking_thread` paths are reviewed by hand so they cannot block.

### D7. M1 scope

Ported in M1: `checker`, `check_expr`, `check_builtin`, `check_type`,
`check_decl`, `check_stmt`, `checker_global`, `types`, `entity`,
`exact_value`, `name_canonicalization`, `build_settings`, one copy of the
microarch tables, `error`, `semantics_writer` (the `-export-semantics` flag,
1:1), `parser.hpp` types, `parser_pos`, the check path of `main.cpp`.

Stubbed: `check_escape` (6,562 lines), `check_atomics` (1,970), asm body
checking and `asm_tables*` (11,438 lines including the retained signature
code), `docs*`, timings, help text. The oracle runs with
`-no-escape-analysis -no-atomic-analysis`. The asm template *signature* check
stays, because `base:runtime` declares one in `Odin/base/runtime/udivmod128_amd64.odin:5-8`.
Semantics export also binds asm body references, including lazy declarations,
to match the pinned writer. Instruction, register, and control-flow
validation remain deferred.

### D8. Models

The orchestrator is Sol and assigns the work. Model choice per task:

| Work | Model |
|---|---|
| Bulk body translation and its compile fixes (Phase 3) | Terra, Luna |
| Signature extraction per file | Terra, Luna |
| Type definitions for the skeleton | Sol-class subagent |
| Shims, especially `big_int.odin` and its tests | Sol-class subagent |
| Writing and revising `RULES.md` | Sol-class subagent or the orchestrator |
| `ast_convert.odin`, `packages.odin`, `main.odin` (new code, Phase 4) | Sol-class subagent |
| Chunks flagged hard by the slicer: `goto`, templates, capturing lambdas, in-place entity or AST rewrites | Sol-class subagent |
| Chunks that did not converge with Terra or Luna | Sol-class subagent |
| Bring-up debugging (Phase 5) | Sol-class subagent |

"The stronger model" elsewhere in this document means a Sol-class subagent.
The rule is cost, not permission: use the cheap models wherever the work is
mechanical and the compiler catches the mistakes, and a Sol-class subagent
wherever a wrong result would be silent or the task needs design. The
orchestrator may escalate any task on its own judgment.

This document, `RULES.md` and the chunk manifest are the only context a
session can rely on; none of them assume memory of an earlier session.

## Operating instructions for the orchestrator

Run the phases in order through the last Phase 5 gate. Do not ask for
confirmation, do not report at gates, do not end a turn to summarise
progress. A gate is a check you run yourself; when it passes, start the next
phase in the same turn.

**One exception:** stop after the Phase 2 gate and report the pilot results,
the skeleton and `RULES.md` for review. Continue when told to.

**Delegate.** The orchestrator plans, dispatches and verifies; it does not
translate. The file is the unit of ownership, the chunk is the unit of work.
Run at most 10-15 agents at a time, in batches, so rulebook fixes from one
batch reach the next.

- Phase 1 types: one agent (two at most) for all struct and enum
  definitions. They reference each other and need one set of conventions.
- Phase 1 signatures: once the types compile, one agent per C++ file. Plus
  one agent for the table scripts and one for the shims.
- Phase 3 wave 1: the small files, one agent per file.
- Phase 3 wave 2: everything else, one agent per chunk, chunks of the same
  file in parallel.
- Phase 5: one agent per failing corpus package or per distinct failure.

Every agent prompt includes `RULES.md`, the rules below, and the file or
chunk it owns. Agents edit only what they own.

**Isolation without git.** Each Phase 3 agent copies `odinc2/` to its own
scratch directory and works and runs `odin check` there. A wave 1 agent hands
back its one `.odin` file. A wave 2 agent hands back a fragment: only the
procedures of its chunk. `tools/stitch` replaces the matching stubs in the
target file by procedure name and fails if a name is missing, duplicated or
not a stub. After each batch the orchestrator stitches, then re-checks the
whole package. Stubs are disjoint, so there is nothing to merge.

**Checkpoints.** `odinc2/` is its own git repository. Commit there locally
whenever it is useful: at least after every gate, after every stitched batch
that checks cleanly, and before every sweep. Never push. This holds for `odinc2/` even though the enclosing
`AGENTS.md` says not to commit; that rule is for the surrounding
repository. Do not commit in, or modify, the surrounding repository (`bac/`, `odinc/`, `tests/`, ...).
`Odin/` is changed only by the Phase 0 checkout.

**Formatting.** Format every `.odin` file with `odinfmt` using the
surrounding repository's `odinfmt.json` (copy it into `odinc2/`). Comments
from the C++ are carried over unchanged.

**Time limits.** Wrap every command that runs code in
`timeout -k 5s 300s <command>`; exit code 124 means a hang to investigate,
not a limit to raise. Never exceed 1200s.

**When something is unclear, decide and record it** in a `## Log` section at
the end of this file (one line: what, why). Defaults for the foreseeable
cases:

| Situation | Do this |
|---|---|
| `core:odin/parser` cannot parse something in the corpus | copy `core:odin/{ast,parser,tokenizer}` into `odinc2/vendor_odin/`, patch there, switch the two importing files |
| A frozen signature is wrong | orchestrator fixes it in the skeleton, re-checks, notifies affected agents |
| A chunk does not converge after the bounded fix rounds | hand it to the stronger model with the error list; if it still fails, leave the stubs, log it, continue |
| A stubbed area (D7) turns out to be needed for a gate | port the minimum needed, log it |
| A corpus package depends on a deferred feature | skip it, log it, continue with the next |
| Diagnostics differ from the oracle's but are reasonable (see Goal) | accept, no log entry needed |
| A package makes no progress for three fix rounds in Phase 5 | log the first difference and its suspected cause, move to the next package, return to it at the end |
| A rule in `RULES.md` proves wrong | fix the rule, sweep translated files |

**Stop and ask only if** the pinned commit cannot be fetched, the installed
`odin` cannot build the skeleton for a reason outside `odinc2/`, or a
decision D1-D8 would have to be reversed. Anything else is yours to decide.

**Done** means the last Phase 5 gate passes: the semantics export is
byte-identical for the whole corpus. Report once, then. Do not start
anything from Phase 6.

## Layout

```
odinc2/
  PLAM.md
  CORPUS.md             ordered cases, oracle results and prerequisites
  RULES.md              translation rulebook, the prompt prefix for workers
  main.odin             flags (core:flags) and driver, from main.cpp
  checker/              one package; the C++ is one translation unit and
                        the files are mutually recursive
    common.odin         shims: containers, strings, memory, threading
    big_int.odin  big_rat.odin
    tokenizer.odin      Token, TokenKind, TokenPos types only
    parser.odin         Ast, AstFile, AstPackage types only (parser.hpp)
    parser_pos.odin
    ast_convert.odin    new: core:odin/ast -> Ast
    packages.odin       driver parts of parser.cpp
    build_settings.odin  build_settings_microarch.odin
    error.odin  exact_value.odin  entity.odin  types.odin
    checker_types.odin  checker_builtin_procs.odin
    checker.odin  checker_global.odin  name_canonicalization.odin
    check_expr.odin  check_builtin.odin  check_type.odin
    check_decl.odin  check_stmt.odin
    check_escape.odin  check_atomics.odin  check_asm.odin    stubs in M1
    semantics_writer.odin
  tools/                table generator, chunk slicer, stitcher,
                        differential runner
```

## Phases

Each phase ends at a gate. Work does not fan out past a gate that fails.

### Phase 0: toolchain and oracle

- Pin measurements and resolved source references are recorded above (D1).
- Differential runner: runs oracle and port on a package with fixed flags
  (`-no-escape-analysis -no-atomic-analysis -max-error-count:<large>
  -target:<explicit>`, no `-microarch:native`), diffs the semantics JSON and
  reports the first difference. It also shows both stderr outputs side by
  side, for information only.
- [`CORPUS.md`](CORPUS.md) lists, in order: empty `main`, `base:runtime`, single `core`
  packages, `examples/all`, `Odin/tests/{internal,issues,core}`, this repo's
  `bac` and `odinc`. Programs with errors (from `tests/issues`) are run only
  to confirm they are rejected with a reasonable message.

Gate: runner reports identical output for oracle against itself.

### Phase 1: skeleton

Everything other files depend on, fixed before any body is translated.

1. **Tables by script, no model in the data path.** X-macro lists and static
   tables: `AST_KINDS` (99), `TOKEN_KINDS` (120), `TYPE_KINDS` (21),
    `ENTITY_KINDS` (12), `BasicKind` (68), builtin procs (314 rows), target
   metrics (28), microarch tables, `t_*` globals (173). The macro counts
   include sentinel rows; `BasicKind` counts values before `Basic_COUNT`,
   excluding the `Basic_byte` alias. From the enclosing repository,
   `timeout -k 5s 300s odin run odinc2/tools/gen_tables` regenerates
   `odinc2/checker/tables_generated.odin`.
2. **Types.** Structs and enums from `checker.hpp`, `parser.hpp`, `types.cpp`,
   `entity.cpp`, `exact_value.cpp`, `build_settings.cpp`, `error.cpp`.
   One agent (two at most) for all of them, using the stronger model.
3. **Signatures.** After the types compile, one agent per C++ file. Every
   in-scope function as an Odin stub with an
   `unimplemented()` body, in the file and order of the C++. Overload names
   and proc groups are decided here. Signatures are frozen: workers request
   changes, they do not make them.
4. **Shims** per D5, with unit tests for `big_int.odin`.

Gate: `odin check odinc2/checker -no-entry-point` reports zero errors.

### Phase 2: rulebook and pilot

- Write `RULES.md` (target: under 4k tokens). Contents: type and call
  mappings, format verbs (`%.*s` + `LIT(x)` to `%s` + `x`, integer verbs to
  `%d`), `case_ast_node`/`ast_node`, truthiness (`if (p)`, `if (x & F)`),
  `i++` in expressions, assignment in conditions, `T &` parameters, `goto`
  patterns, fallthrough, zero init, default arguments, lambdas, what never
  to change (message text, control flow, order).
- Pilot the same three inputs with both models: `entity.cpp`,
  `exact_value.cpp`, one 600-line slice of `check_expr.cpp`.
- Measure compile errors per 1k lines, fix rounds, tokens. Fold recurring
  mistakes back into the rulebook.

Gate: pilot files compile; error rate and cost are acceptable; chunk size is
fixed.

#### Pilot measurements

The expression input was `Odin/src/check_expr.cpp:5021–5619`:
`check_binary_expr`, `make_operand_from_node`, and `update_untyped_expr_type`.
Error rates use physical C++ lines. The first count is from the first check
with all assigned bodies present; the later counts are from repair checks.
Counts include cascading diagnostics. Checks on partial drafts and
post-green review checks are separate.

| Input | Lines | Terra: errors (initial per 1,000 lines) | Luna: errors (initial per 1,000 lines) |
|---|---:|---|---|
| `entity.cpp` | 676 | 0 (0.0) | 15 → 2 → 0 (22.2) |
| `exact_value.cpp` | 1,483 | 4 → 0 (2.7) | 143 → 120 → 84 → 84 (96.4); Sol repair checks: 2 → 0 → 0 |
| `check_expr.cpp` slice | 599 | 0 (0.0) | 180 → 68 → 30 → 25 → 0 (300.5) |

| Model | Uncached input tokens | Cache-read tokens | Output tokens |
|---|---:|---:|---:|
| Terra | 166,257 | 5,525,888 | 31,765 |
| Luna | 337,480 | 10,073,088 | 38,324 |
| Sol repair | 87,380 | 2,142,208 | 14,524 |

Token totals include translation and repair follow-ups. An abandoned,
non-independent Luna expression attempt is excluded; the reported run
started from the frozen skeleton independently. Sol repaired the Luna
exact-value draft in a separate scratch package and the original Luna
counts are retained.

Both assembled pilot packages passed `odin check -no-entry-point` and six
tests each (four bigint tests and the entity and exact-value smoke tests).
The main checker skeleton still compiles separately.
Drafts and logs are under `/tmp/opencode/odinc2-pilot.RiO679/`.

Phase 3's target is **400 physical C++ lines per chunk**, at procedure
boundaries. Keep oversized procedures intact in the manifest; translate
them in smaller internal passes if needed. The 599-line sample required
staged passes even for Terra. Start the bulk work with Terra: it compiled
all three inputs and used fewer tokens in this pilot. Use the stronger
model for hard chunks and bounded failures as specified in D8.

### Phase 3: body translation

- A slicer cuts each C++ file at function boundaries into chunks (size from
  the pilot) and writes a manifest (file, lines, functions, status). It
  annotates each `goto` and each genuine fallthrough in the chunk so they
  cannot be missed.
- `tools/stitch` puts returned fragments into the target file:
  `timeout -k 5s 300s odin run odinc2/tools/stitch -- <file.odin> <fragment>`.
  Each fragment contains named procedures with their frozen signatures and
  attributes. Integrate imports and file-scope declarations separately.
- **Wave 1, one agent per file:** `entity`, `error`, `exact_value`,
  `name_canonicalization`, `semantics_writer`, `parser_pos`,
  `build_settings`, `check_decl`. 11,424 C++ lines. Its purpose is as much to
  harden `RULES.md` as to translate: every recurring mistake becomes a rule
  before wave 2 starts.
- **Wave 2, one agent per chunk:** `types`, `checker`, `checker_global`,
  `check_stmt`, `check_type`, `check_builtin`, `check_expr`. 51,142 C++
  lines, run in batches of 10-15, chunks of one file in parallel.
- A worker gets `RULES.md` and its chunk, translates, runs `odin check` in
  its scratch copy, fixes errors in its own procedures for a bounded number
  of rounds, and reports anything the rulebook did not cover.
- Between batches: stitch, re-check the package, fold new rules into
  `RULES.md`, grep-sweep what is already translated.

Gate: all checker chunks merged, zero compile errors, no `unimplemented()`
outside the D7 stubs and the front-end procedures assigned to Phase 4.

### Phase 4: front end and driver

Written by hand or by the stronger model; this is new code, not translation.

- `ast_convert.odin`, with a round-trip test: every node kind in
  `base`/`core` converts without hitting an unhandled case.
- `packages.odin`, including the `builtin`/`intrinsics` short-circuit.
- `main.odin` on `core:flags` for the flags `check` needs, including
  `-file`, `-no-entry-point`, and repeatable `-export-semantics-for` from
  the corpus.

Gate: `odinc2 check` on an empty `main` reaches the checker and exits.

The integrated CLI passed the empty-main gate. The AST conversion smoke test
converted 1,618 nonempty, non-synthetic files from the pinned `base` and
`core` sources, covering 74 observed AST kinds.

### Phase 5: bring-up

Walk the corpus in order. For each package: run the differential runner, take
the first difference, fix, repeat.

- Crashes and asserts first, then errors reported on programs the oracle
  accepts, then semantics JSON differences.
- Every bug is classified: one-off, or a rule violation that gets a sweep.

Gates, in order:

1. `base:runtime` checks with zero errors.
2. Semantics JSON identical for `base:runtime` and a hello world.
3. Identical for `examples/all`.
4. Identical for the test corpora and this repo's sources. This ends M1.

Bring-up findings:

- The local copy of `core:odin/parser/parser.odin` recognizes
  `#branch_location` as a basic directive and treats `#row_major` and
  `#column_major` as modifiers on a type, including in compound literals.
  The converter sets the pinned `AstMatrixType.is_row_major` field. The
  core AST and tokenizer are still used unchanged.
- The local parser enforces the pinned 100-level nesting budget while
  constructing the AST. All five rejection cases now fail with a
  source-positioned diagnostic, including the nesting-limit case at `10:69`.
- `Odin/tests/internal` exposed 94 missing asm body references. Export now
  binds them through the normal resolver and deferred queues. Its JSON matches
  at 805,108 bytes.
- The final Linux amd64 run matched all 30 accepting cases byte for byte,
  including `core:fmt` (229,732 bytes), and all five rejection cases exited
  with code 1 and a diagnostic on both compilers.

### Phase 6: after M1

Code generation is Milestone 2, below. Also open: escape and atomic
analysis, asm checking, docs writer, multi-threading, parser-only
diagnostics, optional Odin-style rename and idiom pass.

## Token budget

Rough volumes, not costs.

- Translation output: about 70k lines, 1.0-1.3M tokens.
- Translation input: one input per chunk plus repair rounds; the rulebook
  is a stable cached prefix.
- Kept low by: tables generated by script, frozen signatures so workers do
  not explore, fresh session per chunk, scratch copies so each worker sees only its own
  errors, small files first so rule fixes land before the bulk, sweeps instead of rediscovering the same mistake.
- The unbounded part is Phase 5. The differential runner and a debuggable
  oracle are what keep it bounded.

## Risks

| Risk | Mitigation |
|---|---|
| Bugs the Odin compiler does not catch: missed fallthrough, `goto` rewrites, value copy where C++ took a reference | pre-annotated chunks, rulebook, differential runs |
| Float formatting and parsing affect byte equality | use the pinned `gb` formatting shim for serialization and `core:c/libc` where upstream uses `strtod` |
| 128-bit integer alignment depends on the oracle's LLVM version | hard-code the pinned oracle's value |
| `core:odin/parser` gaps block a corpus package | D3 |
| Single-threaded execution blocks on a wait path | D6 review |
| Upstream moves | stay on the pin until M1 is done |

## Milestone 2: code generation on `bac`

Status: B0–B3 passed; B4 Wave 1 is integrated and Wave 2 is in progress.
Everything above stays in force
(operating instructions, formatting, time limits, checkpoints, model roles)
unless this section says otherwise.

### Goal

`odinc2 build <pkg> -build-mode:obj` writes a Linux amd64 ELF object that,
linked by the system toolchain, behaves like the program built by the pinned
`odin`. Object emission is the only mode and must be requested explicitly;
odinc2 does not link.

Finish line: for every program in the M2 corpus (B0), exit code, stdout and
stderr equal the oracle's, or the difference is caused by a `bac` limitation
recorded in `BLOCKERS.md`.

Not in M2: other targets and object formats, debug info, LLVM optimisation
passes, asm templates, Objective-C, wasm, sanitizers, multi-module or
threaded code generation, stencil inlining, `#must_tail`.

### Hard constraints

- **`bac/` is not modified.** Not for gaps, not for bugs, not for
  convenience. A gap or bug becomes an entry in `BLOCKERS.md` (what, minimal
  reproduction, which corpus programs it blocks) and the work moves on. The
  owner fixes `bac` himself.
- `odinc/`, `tests/` and the rest of the surrounding repository are read
  only. Reusable code is copied into `odinc2/backend/`.
- Use Opus 5.5 explorers to confirm facts about `bac` and the C++ before
  building on them. The findings below come from reading, not from running.

### Findings

Measured on `Odin/src` at the pin; estimates are marked.

| Fact | Value |
|---|---|
| LLVM backend | 46k lines in 14 files, 442 distinct LLVM functions, 3,293 call sites |
| Mechanical behind a shim (est.) | about 18.5k lines: `stmt` (96% free of LLVM), `expr` (85%), helpers in `utility`/`general`, generated equal/hasher/map procs, startup and cleanup |
| Needs fresh design (est.) | about 12k: constants, type info tables, calls and prologue, SIMD and matrix arithmetic, the load/store/address primitives |
| Dropped (est.) | about 9k: debug, opt, passes, LLVM type mapping, object emission, asm templates |
| ABI logic (est.) | about 2.8k reusable after retyping from LLVM types to `Type` |
| Seam | about 40 `lb_*` primitives; most used: `lb_type` 496, `lb_emit_conv` 473, `lb_const_int` 221, `lb_emit_load` 202, `lb_create_block` 180 |
| Builtins handled in the backend | 199 (71 SIMD, 128 other) |
| Runtime procedures called by name | 71 call sites |

What `bac` is: a per-procedure code generator. It returns code bytes,
relocations, constants and debug tables. It has no module, symbol table,
global data, object writer or loader, and it does not classify arguments.
All of that is the front end's, as in `odinc/gen.odin` and `odinc/elf.odin`.

What the checker already provides after `check_parsed_files`: all procedure
bodies including instantiated generics (`info.all_procedures`), the minimum
dependency set, `variable_init_order`, `entry_point`, `init_procedures`,
`fini_procedures`, the type info set, foreign imports, constant values and
layouts. Not ported: ABI lowering and name mangling.

`odinc/gen.odin` cannot be adapted; it reads `core:odin/ast` through
`odinc/typecheck`'s own types. Copy and retype from `odinc`: the System V
classifier (`gen.odin:95-318`), the 128-bit helpers (`gen.odin:3078-3432`),
`emit_proc_code`, and `elf.odin`.

### Decisions

**E1. Port behind a shim.** The LLVM backend's lowering code is translated
the same way the checker was, keeping names. A shim is hand-written Odin
that keeps the backend's helper names (`lb_emit_load`, `lb_emit_store`,
`lb_emit_struct_ep`, `lb_emit_conv`, `lb_create_block`, ...) and implements
them on `bac` nodes instead of LLVM calls.

**E2. Values.** `lbValue` carries a `bac` node and a `Type`. A scalar value
is its node. An aggregate value (string, slice, `any`, union, struct, tuple,
complex) is the address of memory holding it, flagged as such. The C++
recovers addresses by inspecting LLVM IR (`lb_is_plain_load`, 142 `LLVMIsA*`
sites); the shim answers those questions from the flag.

**E3. Types and layout.** `lb_type`, `lb_sizeof` and LLVM struct indices are
not ported. Every use is retargeted to `type_size_of`, `type_align_of`,
`type_offset_of` and Odin field indices. This is a rule for translators, with
the shim offering same-named helpers that take `^Type`.

**E4. Control flow: block adapter.** `lb_create_block`, `lb_start_block`,
`lb_emit_jump`, `lb_emit_if` are implemented on raw `bac` nodes with lazy
memory phis. Each block keeps provisional control and memory nodes, edge
snapshots, and its own current control and memory when emission resumes.

- Lowerers mark loop headers explicitly at block creation. At sealing, the
  adapter merges multiple entry or backedges into the Loop's two inputs,
  or dissolves a Loop with no backedge.
- Local variables are stack slots. Explicit SSA value phis, such as those
  for short-circuit expressions, use edge handles to identify incoming values.
- Seal the CFG before optimization. Late edges may make a block reachable.
  Drop unreachable paths and collapse single-predecessor Regions during sealing.
- Model `LLVMBuildSwitch` as an if-chain and constant-branch erasure by
  disabling the unused edge. The aggregate copy inserted with
  `LLVMPositionBuilderBefore` (`llvm_backend_stmt.cpp:2989`) still needs
  a snapshot strategy under E2.
- The client creates no `Jump` or `Always` nodes and never runs peepholes on
  its placeholder nodes.

The B1 cases passed with the raw adapter, including late switch fallthrough
and multiple backedges. Keep this route for translation.

**E5. Odin calling convention fits `bac`.** Non-register aggregates use
pointers and returns use up to two registers per class, with larger results
returned through a hidden pointer.

The pinned compiler uses the LLVM C convention and appends the Odin
`context` pointer as the last ordinary argument. This is the default in
`odinc2`. The optional `-odin-swiftself` object-build flag uses a custom
`bac` convention for Odin calls, passing context in R13 as LLVM's
`swiftself` attribute does. R13 is preserved on return; ordinary results
keep their existing registers. Use the same context convention for both
ends of an Odin call. C and contextless calls do not pass an implicit
context in either mode.

Context placement is only one part of mixed-object compatibility. Pinned
Odin can split multiple results into separate output pointers, while the
port currently classifies the combined tuple as a single ABI result.

For B5, the pinned SysV classifier is `Odin/src/llvm_abi.cpp:1368–2195`.
Use `odinc/gen.odin:95–318` as a starting point for the `bac` interface;
its classifier also treats padding as integer data. Cross-check padded
float aggregates, packed and tagged unions, sub-word extensions, hidden
result pointers, and register exhaustion with C callers and callees.

**E6. Constants and data.** `lb_const_value` and the type info tables are
redesigned to write bytes plus relocations into front-end-owned globals,
which the ELF writer emits. Nothing is needed from `bac`.

**E7. Unsupported features.** One registry, three behaviours.

| Mode | Flag | Behaviour |
|---|---|---|
| Default | none | the operation compiles to a trap; the compiler prints a list of what was replaced and where |
| Errors | `-unsupported:error` | every replacement is a compile error; the output is the porting to-do list |
| Plain atomics | `-plain-atomics` | atomics become ordinary loads and stores, thread-locals become ordinary globals; everything else still traps |

Sorting of `bac`'s gaps:

| Handling | Items |
|---|---|
| Emulate in the front end | 128-bit integers as pairs with libgcc calls; `bswap`, `clz`, rotates, bit reverse; overflow and saturating arithmetic; switch as if-chain; `sqrt`, `floor`, `ceil`, `trunc`, `min`, `max`, `fma` through library calls; `f16` through conversion library calls; `expect`, `prefetch`, `cpu_relax` as no-ops; `debug_trap` as trap; byte-swapped endian types |
| Registry (trap by default) | atomics and fences; thread-locals; volatile and non-temporal access; SIMD operations without a lowering (see the limited B6 scalar lowering below); asm templates and raw inline asm (`cpuid`, `xgetbv`, valgrind); `alloca`; return, frame and stack address; `c_va_*`; Objective-C; wasm intrinsics; `syscall` outside Linux amd64; naked procedures |
| `BLOCKERS.md` when hit | missing `AL` for C varargs calls; stack arguments not 8 bytes in C calls; more than two return registers in C calls; automatic FMA fusion changing float results; any `bac` assert or miscompile |

`base:runtime` declares an asm template on amd64 (`udivmod128`); it goes
through the registry like any other.

**E8. Type representation.** How types `bac` lacks are carried.

| Type | Representation | Operations |
|---|---|---|
| `f16`, `f16le`, `f16be` | 16-bit integer holding the bits; never a float register | widen with `runtime.f16_to_f32`, operate or compare in `f32`, narrow with `runtime.f32_to_f16` (`base/runtime/internal.odin`) |
| `complex32`, `quaternion64` | memory aggregate of `f16` | as above, per component |
| `i128`, `u128` and endian variants | two 64-bit halves in memory | add, subtract, compare, shifts and bit operations by hand; multiply, divide and float conversion through library calls, as in `odinc/gen.odin:3078-3432` |
| Endian integers and floats | the platform type with stored bytes possibly swapped | unchanged from the C++: convert to platform order, operate, convert back. Only `lb_emit_byte_swap` is reimplemented: shifts, masks and ors for 16, 32, 64 bits; halves swapped and exchanged for 128; floats through a bit cast |
| Other complex and quaternion, matrices | memory aggregates | scalar code per component |
| `bool` kinds, `rune`, `typeid`, pointers | integers of their size | native |
| `#simd` vectors | address-backed values, loaded into `bac` vector nodes for supported SSE2 arithmetic | limited scalar lane lowering for B6; remaining operations use the registry |

`f16` in a foreign C call is a registry item; the convention needs a float
register.

**E9. Three tiers, and how a feature moves between them.**

1. Emulated: correct, silent, no flag. The first row of the sorting table in
   E7 and everything in E8.
2. Unsupported: the registry. One operation is replaced by a trap; emission
   of the rest of that block stops, as it is unreachable; the rest of the
   procedure and program compiles. A procedure whose body is an asm template
   is a procedure that traps.
3. Atomics and thread-locals: tier 2 by default, tier 1 under
   `-plain-atomics`.

A tier 1 emulation that turns out wrong, or that does not converge, is moved
to tier 2 and logged. A silent miscompile is never left in place: if a
feature cannot be made correct, it traps.

**E10. Layout.**

```
odinc2/
  backend/              one package, imports ../checker and ../../bac
    shim.odin           lbValue, lbAddr, the ~40 primitives
    blocks.odin         block adapter (E4)
    abi.odin            classification on ^Type; Odin and C conventions
    data.odin           globals, constants, relocations
    unsupported.odin    registry (E7)
    elf.odin            copied from odinc
    llvm_backend*.odin  translated files, C++ names kept
  BLOCKERS.md
  RULES-BACKEND.md
```

### Phases

**B0. Corpus and runner.** A runner that builds a program with the oracle
and with odinc2 (`-build-mode:obj`, then the same link step for both where
possible), runs both under `timeout`, and compares exit code, stdout and
stderr. Corpus, in order: empty `main`; a program printing through
`runtime.print_string`; `fmt.println` hello world; the surrounding
repository's `test-programs/`; the programs in `tests/TESTS.md` as
standalone files; selected `Odin/tests/core` and `Odin/tests/internal`
packages. Record for each which flags it needs (`-plain-atomics`).

Gate: the runner reports identical behaviour for oracle against itself.

On Linux amd64 the pinned oracle needs `-use-single-module` to produce the
requested single `.o`; otherwise it emits multiple objects. The system C
driver links the empty, runtime-printing, and `fmt` smoke programs with
`cc -no-pie <object> -lm -o <executable>`.
`tools/build-diff` checks the resulting processes' exit status or signal
and compares both output streams as bytes.
The integrated runner matched all 358 execution cases against the oracle
itself. See `CORPUS-BACKEND.md` for the case list and the separate generated
stress suite.

**B1. Spike: shim core and block adapter.** Hand-written by a Sol-class
agent: `shim.odin` for scalars, loads, stores, locals, calls;
`blocks.odin`; `elf.odin`; a minimal driver. Test procedures are built by
calling the shim directly, without any translated code, and cover: nested
`if`, `for` with `break`/`continue`/labels, switch with `fallthrough` and a
late default, short-circuit conditions into shared blocks, a phi site,
code after `return`, an infinite loop, a loop with several back edges.
Each runs natively and its result is checked.

Gate: all spike procedures run correctly at every `bac` optimisation level.
This decides E4. Then stop once and report (the one review stop of M2):
which route E4 takes, the shim API, and `BLOCKERS.md` so far.

Source audit for this spike:

- Generated map procedures also use `loop`, `slot-loop`, `scan-loop`, and
  `swap-loop` as headers (`Odin/src/llvm_backend.cpp:790,1030,1116,1138`).
- Use the incoming control and memory directly for a single predecessor:
  `bac/gcm.odin:58–59` assumes a Region has more than one input.
- Finalize loop headers before `ssa.opt`. A `Loop` takes one entry and one
  backedge (`bac/meta/meta.odin:1001–1007`); merge multiple backedges with
  their own memory phi, and resolve or dissolve lazy phis using
  `bac/ssa/ssa.odin:404–446`. Run structural SSA optimization even at level
  zero, before selecting the amd64 node spec.
- Exercise late forward edges and block resumption. Union equality and
  hashing add case edges after emitting their bodies
  (`Odin/src/llvm_backend.cpp:377–406,540–555`). A mid-list default can
  fall through to an already-emitted case (`Odin/src/llvm_backend_stmt.cpp:2368–2465`),
  and the nontrivial switch resumes its condition block. The adapter must
  distinguish a block whose edges are still pending from a dead block.
- The ELF writer in `backend/elf.odin` emitted objects from `bac` at all
  six optimization levels. They linked with the system C driver and ran
  correctly, exercising local and foreign calls, procedure and data
  addresses, and constant-pool alignment.
- `tools/backend-spike` passed 186 native results across all six
  optimization and register-allocation configurations with stencil inlining
  disabled. The intentional infinite loop reached native code and timed
  out in a separate process at each level.

**B2. Skeleton.** As Phase 1 above: types from `llvm_backend.hpp` rewritten
for E2 by one agent; one agent per file for signatures and stubs; dropped
files and functions (debug, opt, passes, LLVM type mapping, asm, Objective-C)
are not stubbed but listed in `backend-manifest.json` as excluded.

Gate: `odin check odinc2/backend -no-entry-point` reports zero errors.

The integrated skeleton passes with 380 stubs. The source manifest records
the B4/B5 split, excluded definitions, and the Linux amd64 Clang audit
annotations. The B1 native harness still passes all 186 result checks.

**B3. Rulebook and pilot.** `RULES-BACKEND.md` adds to `RULES.md`: `.value`
handling, E2 and E3 rewrites, what to do at a direct `LLVM*` call (use a
shim primitive; if none fits, stop and request one, never improvise),
`LLVMIsConstant` branches, attributes and metadata (dropped). Pilot on
`lb_build_if_stmt` (`llvm_backend_stmt.cpp:3340–3447`),
`lb_build_range_interval` (`llvm_backend_stmt.cpp:1020–1141`), and
`lb_build_expr_internal` (`llvm_backend_expr.cpp:4733–5090`). The latter
fits in one procedure-sized translation fragment.

Gate: pilot compiles and its procedures run correctly in the B1 harness.

All three procedures are integrated. The B1 native pipeline passed 54 `if`,
126 interval-loop, and 84 expression results across six configurations.
The isolated fixtures supply dependencies still scheduled for B4/B5, so
these checks exercise the pilot procedures rather than the build command.
The expression pilot merges scalars by edge and snapshots aggregate branch
values into private storage.

**B4. Translation.** Waves and stitching as in Phase 3. Wave 1:
`llvm_backend_stmt.cpp` (or its fresh rewrite if E4 failed). Wave 2:
`expr`, the mechanical parts of `utility`, `general`, `proc` (call
expressions, variadics, non-SIMD builtins), `backend` (equal, hasher, map
procedure generators, startup, cleanup, main).

Gate: zero compile errors, no `unimplemented()` outside B5's list.

All 52 Wave 1 statement procedures are integrated. The package checks and
the B1 native harness still passes. The translated paths use the frozen
B5 seams for aggregate storage, typed calls, overflow, and procedure ABI;
full statement execution remains a bring-up gate.

The expression pilot also passed its 84 native results with the translated
`lb_build_cond` replacing the fixture's branch builder.

All Wave 2 procedures are integrated. The backend package checks, and the
stub audit found no `unimplemented()` bodies outside the B5 manifest.
Generated equality, hashing, and map procedures return module symbols;
each caller materializes the symbol in its own graph.

**B5. Hand-written parts.** Sol-class agents, new code: `data.odin` and the
redesign of `lb_const_value` and the type info tables (E6); the type
representations of E8; `abi.odin`,
`lb_emit_call`, `lb_begin_procedure_body`, `lb_create_procedure` (E5);
`lb_emit_conv` transmutes; vector and matrix arithmetic (scalar paths;
vectors through the registry); the builtin dispatcher against the E7 table;
the driver replacing `lb_generate_code`; name mangling; the instrumentation
pass (about 100 lines); the flags of E7 and `-build-mode:obj` in
`main.odin`.

Gate: an empty `main` builds, links and exits 0.

The object-mode gate passed with `-plain-atomics` and external linking via
`cc -no-pie -lm`. The driver uses the typed Odin/SysV ABI, E6 data and RTTI,
and E7 diagnostics and traps. Procedure instrumentation currently uses the
E7 return-address trap when the callbacks are enabled.

**B6. Bring-up.** Walk the corpus in order; first difference, fix, repeat;
three rounds without progress moves on, as in Phase 5. A crash or wrong
result traced into `bac` goes to `BLOCKERS.md` with a reproduction built
from `bac` API calls only, and every corpus program it blocks is marked.

Gates, in order:

1. `runtime.print_string` program matches.
2. `fmt.println` hello world matches.
3. `test-programs/` match.
4. `tests/TESTS.md` programs match.
5. The selected `Odin/tests` packages match, or are marked blocked.

The first two B6 gates pass: `runtime.print_string` matches the 33 bytes on
stderr and `fmt.println` matches the 14 bytes on stdout. Ordinary local slots
use offsets from one aligned frame base, reducing register pressure in
`fmt_struct_fields`; over-aligned slots retain their own alignment. The
`program/module-imports` slice backing now uses module storage when built by
a global initializer, and `program/int128` uses the SysV libgcc division
and remainder helpers in place of the pinned runtime's assembly template.
See `BLOCKERS.md` for the confirmed `bac` failures and reproductions.

For the generic Linux amd64 corpus, the port uses scalar lane operations
for integer comparisons, masks, selection and reductions, including the
16-bit lane reduction that `bac` miscompiles. It also materializes vector
broadcasts and lane memory operations. This is a limited addition to the
original SIMD plan. `runtime.cstring_len` uses `strlen` after the pinned
nil check, so the selected upstream tests do not reach the runtime's
volatile SIMD scan.

The verified configuration is generic Linux amd64. A separate
`-microarch:x86-64-v3` byte-scanner probe hit the register-allocation round
limit in `runtime::chacha8rand_refill_simd256`. That integration failure has
not been isolated to a `bac`-only reproduction. Custom ELF link sections
also remain unsupported.

The default object ABI was cross-linked in both directions with pinned
Odin. R13 mode was cross-linked in both directions with LLVM C objects
using `swiftself`. The fixture passed enough integer arguments to use the
stack, returned an aggregate by hidden pointer, and made an indirect
callback under a different context.

All 358 B0 executable comparisons passed in each context ABI mode:
default and `-odin-swiftself`. The B1 harness passed 186 native results
across six configurations, and the checker still matched all 30 accepting
semantics exports and five rejections.

### Risks

| Risk | Mitigation |
|---|---|
| E4 holds on the spike but another upstream edge pattern differs | verify edge handles and final reachability with a focused native reproduction |
| Aggregate-as-address (E2) is applied inconsistently by translators | rulebook, and shim helpers that assert on the flag |
| `bac` asserts on adapter-built graphs (phi and region input counts, Loop with more than two inputs, dangling nodes) | covered by the B1 spike cases; otherwise `BLOCKERS.md` |
| Float output differs because of FMA fusion | compare with it noted; log programs affected |
| Hello world reaches atomics or thread-locals | corpus entries record that they need `-plain-atomics` |
| Estimates of the mechanical share are off | B3 pilot measures it before the bulk |

## Log

- The checker gate uses `-no-entry-point` because the checker is a library:
  the pinned compiler otherwise requires `main`; with it, unused procedure
  bodies are still checked.
- For the oracle's `base:runtime` corpus entry, check `base:runtime` with
  `-no-entry-point`. Checking the checkout path directly triggers the
  reserved package-name error. The default semantics export is 63 bytes
  with empty arrays. Pass repeated
  `-export-semantics-for:<absolute .odin file>` flags to select its files
  (`Odin/src/semantics_writer.cpp:457-471`); selecting the installed
  `core.odin` produced identical 71,882-byte exports twice.
- `Odin/examples/all` uses a scratch `ODIN_ROOT` with four vendor archives
  built by the upstream scripts, as documented in `CORPUS.md`.
- The pinned Linux amd64 oracle reports 16-byte alignment for both `i128`
  and `u128`, confirmed with `align_of` assertions.
- The skeleton uses `strings.Builder` for `gbString`, retaining its growable
  storage and allocator. C++ `String` remains `string`.
- Preserve the pinned `gb` formatter for `%.17g`: the oracle serializes
  `f64(0.1)` as `0.10000000000000000`, unlike libc.
  The shim also preserves the pinned Linux amd64 conversion behavior at
  and above `2^63`. All 26 scratch oracle vectors matched, including
  boundary neighbors, large finite values, and nonfinite values.
- The exact-value pilot hashes Odin's object bytes in the fallback for
  unhandled value kinds; check C++ layout parity if that branch is reached.
- The semantics writer's attribute interfaces use pointers to dynamic
  arrays, so they can refer directly to the owning declaration's array.
  Its indexed entity pointer is `[^]SemanticsEntity`.
- Wave 1 checks cleanly with no unimplemented bodies in its eight files.
  Scratch checks matched three pinned type ID hashes and byte-identical
  semantics JSON for the empty export and a package declaration with no
  identifiers. The full corpus is still a Phase 5 gate.
- `check_decl` iterates the insertion-ordered `PtrSet` shim where C++
  iterates hash slots. Revisit this if dependent traversal order affects
  the differential output.
- The reproducible Wave 2 manifest covers 858 procedures in 125 chunks.
  It marks 31 chunks as hard and keeps all 17 oversized procedures intact.
- The first ten Wave 2 `types.cpp` chunks are integrated (211 procedures).
  Stitch accepts the optional trailing comma that `odinfmt` adds or removes
  when it wraps a signature; other header token differences still fail.
- `print_global_groups` is part of the D7 timing exclusion: its only caller
  gates it on `internal_global_entity_graph`. The import-stage and entity
  timing hooks still need inactive implementations because the check path
  calls them even with that option off.
- All `types.cpp` and checker-critical `checker_global.cpp` Wave 2 chunks
  are integrated and the whole checker compiles. The single-threaded wait
  shim now asserts on an unsignalled wait without a current-thread owner.
  The `MultiMap` shim keeps per-key insertion order; a wrapped upstream
  bucket cluster can reorder entries on rehash, which can affect which
  placeholder a global `when` trial sees first.
- The pinned utf8proc width table is generated for foreign-name validation.
  The checker reproduces explicit and default microarchitecture names
  without LLVM; `-microarch:native` is outside the fixed corpus.
- `add_semantic_attributes` takes a pointer to the owning dynamic array
  header. Its callers pass the address of the source field, rather than a
  temporary header.
- The first twelve `checker.cpp` chunks are integrated (150 procedures).
  `check_asm_template_body_later` retains the kind assertion and omits the
  D7 body-scheduling hooks. The declaration and signature checks remain.
- The remaining `checker.cpp` chunks are integrated. The asm body worker
  and queued body checker remain D7 stubs. The check entry point drains
  queued RAD Debugger views without generating display metadata.
- The Unicode width generator optionally emits the pinned identifier
  classification table as well. Identifier validation preserves the
  upstream first-rune-only quirk in `string_is_valid_identifier`, distinct
  from the scanning loop in `is_string_an_identifier`.
- All ten statement-checker chunks are integrated. The range checker skips
  atomic-analysis scheduling under D7; the return checker keeps the
  `check_unsafe_return` fallback for disabled escape analysis.
- All seventeen type-checker chunks are integrated. Struct and bit-field
  tags share the pinned string-unquoting implementation and its allocation
  contract.
- The builtin helpers are integrated. Linux `#load` and `#load_directory`
  use descriptor-relative confinement, and the directory prefetch cache
  keeps its own path copies. Phase 4 must register sandbox and collection
  roots in the upstream order when `-sandbox-root` is supplied.
- All forty-two expression-checker chunks are integrated. Switch case maps
  retain duplicate hash entries, and compound AST byte copies use slices;
  the direct libc call type-checked but failed to link. Scratch tests cover
  integer conversion distances and bounds, UTF-16 constants, the nine
  builtin hash selectors, and the exact text of an attribute expression.
- All 125 Wave 2 chunks are integrated, including the 6,121-line builtin
  dispatcher. The checker compiles and a scratch executable links the
  checker entry point without LLVM. The only remaining checker stubs are
  the nine D7 procedures and the Phase 4 front end.
- The unmodified core parser passed a syntax preflight on 68 files from
  `base:runtime` and `core:{fmt,strings,bytes,strconv}`, including all five
  `core:fmt` files. The check driver must resolve inputs such as `core:fmt`
  through the collection registry before package discovery.
- In isolated checks, the export for a single integer constant matched the
  oracle byte for byte. The checker also passed smoke checks for dependency
  group ordering, Linux amd64 struct layout, and initialization of the
  universal scope and checker queues.
- `ScopeMap`'s const and mutable `begin`/`end` overloads collapse to one
  procedure each because the bodies and mapped Odin types are identical.
- Checkpoint commits are left to the operator per the enclosing `AGENTS.md`.

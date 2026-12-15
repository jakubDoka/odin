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
that checks cleanly, and before every sweep. Never push. Do not commit in,
or modify, the surrounding repository (`bac/`, `odinc/`, `tests/`, ...).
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

Escape and atomic analysis, asm checking, docs writer, multi-threading,
parser-only diagnostics, optional Odin-style rename and idiom pass.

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

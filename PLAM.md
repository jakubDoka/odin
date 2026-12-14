# odinc2: port of the Odin type checker to Odin

Status: plan agreed, nothing executed yet. Decisions `D1`..`D8` are settled.
`Odin/` is already checked out at the pin.

## Goal

Milestone 1 (M1): `odinc2 check <pkg> -export-semantics:json` writes a file
byte-identical to the C++ compiler's, across the corpus in Phase 0. That is
the termination condition.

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

Measured on `Odin/` at `62b013d` (upstream master); to be re-measured at the
pin, see D1.

| Fact | Value |
|---|---|
| C++ in checker scope | about 85-90k lines |
| C++ in M1 after stubbing (see Scope) | about 70k lines |
| Functions (`gb_internal`) in scope | about 1,800 |
| Largest files | `check_expr` 15.8k, `check_builtin` 9.3k, `checker` 8.6k, `types` 6.4k, `check_type` 5.8k |
| Build flags | 138, of which 95 apply to `check` |
| `goto` / genuine switch fallthroughs | 54 / est. 30-50 |
| Overloaded diagnostics | `error`, `warning`, `syntax_error` on `Token`, `TokenPos`, `Ast *` |
| Templates | 53, all in `check_asm*`, `check_escape`, `name_canonicalization.hpp` |
| Dependencies on LLVM code | none in checker files except microarch defaults and `LLVM_VERSION_MAJOR` (affects 128-bit integer alignment) |

Findings that constrain the design:

1. **The checker mutates the AST.** It writes about 30 fields across 20 node
   kinds (`tav` on every expression, `Ident.entity`, `scope` on 12 kinds),
   builds or rewrites nodes at about 20 sites and clones subtrees at about 15.
   `core:odin/ast` has no slot for any of it.
2. **The C++ parser precomputes data the checker reads**: literal values
   (`exact_value_from_token`), interned identifier names, calling convention
   enums, proc tags copied onto body state flags.
3. **`Type`, `Entity`, `ExactValue`, `Ast` are kind-tagged raw unions**, and
   entities are re-kinded in place at about 13 sites. They must stay
   `struct { kind, using _: struct #raw_union {...} }`, not Odin tagged unions.
4. **There is no single-threaded switch** in the C++ checker; most stages add
   thread pool tasks unconditionally.
5. **`core:odin/parser` lags the compiler** in a few places: proc suffix tags
   `#no_type_assert`, `#type_assert`, `#require_results` are dropped;
   `#branch_location` is not recognised; `#no_capture` parameters are
   rejected; some inline-asm operand forms are lossy. None of the first three
   are used in `base`/`core`/`vendor`.
6. **`base:builtin` and `base:intrinsics` are never parsed** by the C++
   compiler. `parse_setup_import_decl` returns early for the reserved names
   (`parser.cpp:7137-7141`) and the checker maps them to synthetic scopes
   (`checker.cpp:6229-6234`). The port does the same.
7. **An oracle exists**: `odin check -export-semantics:json`
   (`semantics_writer.cpp`, 850 lines) writes sorted, pointer-free output.
   Verified deterministic on the installed compiler: three runs on
   `examples/demo`, one with `-thread-count:1`, gave identical files.
8. **Toolchain mismatch today**: installed compiler is nightly `709b1cf`
   (LLVM 20.1.8); the checkout is `62b013d` and its `core:odin/ast` already
   differs. The checkout's build script supports LLVM 17-22; the system has
   23.1.5.

## Decisions (settled)

### D1. Toolchain pin

`Odin/` is checked out at `709b1cf` (2026-12-01), the commit of the installed
nightly (LLVM 20.1.8). The installed `odin` is the compiler for odinc2 and
the oracle; its `base`/`core` are the sources being checked, and its
`core:odin` is identical to the checkout's.

The line counts and every `file:line` reference in this document were
measured on `62b013d`, two weeks newer (171k lines of C++ against 167k at the
pin). Treat them as approximate and re-resolve them in Phase 0.

A locally built debug oracle (needs LLVM 17-22) is optional but useful in
Phase 5: comparing against C++ in gdb is the cheapest way to find a
divergence.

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

- about 80-110 syntax diagnostics only the C++ parser reports; not required
  (see Goal)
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
the 15 `mp_*` functions it calls directly. `core:math/big` returns errors and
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

Stubbed: `check_escape` (6.7k), `check_atomics` (2k), asm body checking and
`asm_tables*` (about 11k), `docs*`, timings, help text. The oracle runs with
`-no-escape-analysis -no-atomic-analysis`. The asm template *signature* check
stays, because `base:runtime` declares one on amd64.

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

- Re-measure at the pin and re-resolve the `file:line` references in this
  document (D1).
- Differential runner: runs oracle and port on a package with fixed flags
  (`-no-escape-analysis -no-atomic-analysis -max-error-count:<large>
  -target:<explicit>`, no `-microarch:native`), diffs the semantics JSON and
  reports the first difference. It also shows both stderr outputs side by
  side, for information only.
- Corpus list, in order: empty `main`, `base:runtime`, single `core`
  packages, `examples/all`, `Odin/tests/{internal,issues,core}`, this repo's
  `bac` and `odinc`. Programs with errors (from `tests/issues`) are run only
  to confirm they are rejected with a reasonable message.

Gate: runner reports identical output for oracle against itself.

### Phase 1: skeleton

Everything other files depend on, fixed before any body is translated.

1. **Tables by script, no model in the data path.** X-macro lists and static
   tables: `AST_KINDS` (98), `TOKEN_KINDS` (120), `TYPE_KINDS` (21),
   `ENTITY_KINDS` (12), `BasicKind` (69), builtin procs (314 rows), target
   metrics (29), microarch tables, `t_*` globals (174).
2. **Types.** Structs and enums from `checker.hpp`, `parser.hpp`, `types.cpp`,
   `entity.cpp`, `exact_value.cpp`, `build_settings.cpp`, `error.cpp`.
   One agent (two at most) for all of them, using the stronger model.
3. **Signatures.** After the types compile, one agent per C++ file. Every
   in-scope function as an Odin stub with an
   `unimplemented()` body, in the file and order of the C++. Overload names
   and proc groups are decided here. Signatures are frozen: workers request
   changes, they do not make them.
4. **Shims** per D5, with unit tests for `big_int.odin`.

Gate: `odin check odinc2/checker` reports zero errors.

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

### Phase 3: body translation

- A slicer cuts each C++ file at function boundaries into chunks (size from
  the pilot) and writes a manifest (file, lines, functions, status). It
  annotates each `goto` and each genuine fallthrough in the chunk so they
  cannot be missed.
- `tools/stitch` puts returned fragments into the target file (see
  Operating instructions).
- **Wave 1, one agent per file:** `entity`, `error`, `exact_value`,
  `name_canonicalization`, `semantics_writer`, `parser_pos`,
  `build_settings`, `check_decl`. About 12k lines. Its purpose is as much to
  harden `RULES.md` as to translate: every recurring mistake becomes a rule
  before wave 2 starts.
- **Wave 2, one agent per chunk:** `types`, `checker`, `checker_global`,
  `check_stmt`, `check_type`, `check_builtin`, `check_expr`. About 100
  chunks, run in batches of 10-15, chunks of one file in parallel.
- A worker gets `RULES.md` and its chunk, translates, runs `odin check` in
  its scratch copy, fixes errors in its own procedures for a bounded number
  of rounds, and reports anything the rulebook did not cover.
- Between batches: stitch, re-check the package, fold new rules into
  `RULES.md`, grep-sweep what is already translated.

Gate: all chunks merged, zero compile errors, no `unimplemented()` outside
the D7 stubs.

### Phase 4: front end and driver

Written by hand or by the stronger model; this is new code, not translation.

- `ast_convert.odin`, with a round-trip test: every node kind in
  `base`/`core` converts without hitting an unhandled case.
- `packages.odin`, including the `builtin`/`intrinsics` short-circuit.
- `main.odin` on `core:flags` for the flags `check` needs.

Gate: `odinc2 check` on an empty `main` reaches the checker and exits.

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

### Phase 6: after M1

Escape and atomic analysis, asm checking, docs writer, multi-threading,
parser-only diagnostics, optional Odin-style rename and idiom pass.

## Token budget

Rough volumes, not costs.

- Translation output: about 70k lines, 1.0-1.3M tokens.
- Translation input: about 120 chunks; rulebook is a stable cached prefix.
- Kept low by: tables generated by script, frozen signatures so workers do
  not explore, fresh session per chunk, scratch copies so each worker sees only its own
  errors, small files first so rule fixes land before the bulk, sweeps instead of rediscovering the same mistake.
- The unbounded part is Phase 5. The differential runner and a debuggable
  oracle are what keep it bounded.

## Risks

| Risk | Mitigation |
|---|---|
| Bugs the Odin compiler does not catch: missed fallthrough, `goto` rewrites, value copy where C++ took a reference | pre-annotated chunks, rulebook, differential runs |
| Float formatting and parsing differ from C (`%.17g`, `strtod`) | call `core:c/libc` at those sites |
| 128-bit integer alignment depends on the oracle's LLVM version | hard-code the pinned oracle's value |
| `core:odin/parser` gaps block a corpus package | D3 |
| Single-threaded execution blocks on a wait path | D6 review |
| Upstream moves | stay on the pin until M1 is done |

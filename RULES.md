# Checker translation rules

The source is `Odin/src/` at `709b1cf`. `PLAM.md` defines scope, exceptions,
and the phase gates. Translate the assigned procedures in source order using
the compiled `odinc2/checker` skeleton.

## What stays the same

- Keep identifiers, comments, diagnostic wording, evaluation order, side
  effects, and control flow. Append `_` when an Odin keyword or a builtin
  used in the same scope conflicts. Otherwise change names only for a
  method receiver or a frozen overload name. Keep the upstream
  capitalization and use the exact names already in the skeleton.
- Preserve full enum member spellings. Use `Ast_BinaryExpr`, `Token_in`,
  `Addressing_Invalid`, and `ExactValue_Integer` as declared, never
  shortened selectors such as `.BinaryExpr`, `.In`, or `.Invalid`.
- Keep each procedure in its source file. Do not fix upstream behavior,
  merge similar branches, add fast paths, or replace a missing dependency
  with a dummy result. Report signature changes to the orchestrator.
- Leave out only work deferred by D7. In particular, keep the asm signature
  checks. An entry point stubbed in D7 does not make all callers out of scope.

## Types and calls

| C++ | Odin |
|---|---|
| `String`, `str_lit("…")` | `string`, `"…"` |
| `String16` | `String16`; both its count and indices are UTF-16 code units |
| `gbString` | `gbString` (`strings.Builder`); use `strings.to_string` for a borrowed view |
| `int`, `isize`, `usize` | `i32`, `int`, `uint`, unless the frozen signature already differs |
| `void *`, `T *`, indexed `T *` | `rawptr`, `^T`, `[^]T`; follow the skeleton |
| `T &` | `^T` when the caller's storage is used; pass `&value` and use `p^` for the whole value |
| Read-only `T const &` | Follow the signature; a copy is valid only when address identity and mutation are irrelevant |
| `gbAllocator` | `Allocator` |
| `Array<T>`, `Slice<T>` | `[dynamic]T`, `[]T`; preserve the distinction between changing a container and changing its elements |
| `BigInt`, `mp_int`, `BigRat` | `big.Int`, `big.Int`, `big.Rat` through the checker aliases |
| `nullptr`, `T x = {}`, `T{}` | `nil`, `x: T`, `T{}` |
| `auto x = expr`, `T const x = expr` | `x := expr` or `x: T = expr`; `::` is for compile-time constants and declarations |

- Keep `Type`, `Entity`, `Ast`, and `ExactValue` as a kind plus raw union.
  Rekinding writes the existing object; do not allocate a replacement or
  turn its union into an Odin tagged union. Keep the source write sequence.
  For a copy of only the variant bytes, derive the offset and length from
  the Odin layout and copy just that byte range.
  Use Odin slice `copy` for raw byte ranges; calling `libc.memmove` directly
  can type-check but fail to link with the pinned compiler.
- `ast_node` and `case_ast_node` are C++ macros, not callable procedures.
  Expand `ast_node(be, BinaryExpr, node)` to `be := &node.BinaryExpr` after
  checking the kind. Outside a switch keep the upstream kind assertion
  and its message. In `case_ast_node`, the selected case establishes the
  kind; still bind the address of the payload. Apply the same approach
  to the other raw-union helpers. Accessors such as
  `AstTypeAndValue_value(&node.tav)` return a pointer: dereference for a
  value argument, keep the pointer for a reference. Use the existing setter.
- Rewrite `array_add(&values, item)` as `append(&values, item)`. Use
  `len(values)` for counts. Both `for i := 0; i < len(values); i += 1` and
  `for i in 0 ..< len(values)` re-evaluate the count on the pinned compiler,
  so either preserves `for_array`'s changing bound. Use `for &item in …`
  or address indexing when the body mutates the element. Take `values[:]`
  when the callee expects a slice.
- Call the supplied map/set/queue shims. `map_get` returns a pointer to an
  entry or `nil`, including when the stored value is its zero value.
  `ptr_set_update` returns whether the key **already existed**. Do not
  iterate a native map when insertion order or a snapshot matters.
- If upstream distinguishes nil backing data from non-nil empty text,
  preserve that distinction with `raw_data`. The pinned `String16`
  ordering compares native bytes, not runes or numeric UTF-16 code units.
  `strings.replace_all` returns a valid string even when its boolean
  reports that no replacements were made; keep the string in both cases.
- Use `big_int_*`, `mp_*`, and `big_rat_*` with the original argument order.
  The rational fields `num` and `den` are `.a` and `.b`. Do not substitute
  core division or a shift without checking truncation, remainder sign,
  rounding, and output/input aliasing. Copy integer digits through the
  helpers, not by copying a header when the source makes a deep copy.
- Preserve the representation being hashed. The pinned Linux amd64
  libtommath hash reads 60-bit magnitude digits in native `u64` words,
  low word first. For that hash, pack with `big.internal_int_pack` and
  four nail bits rather than hashing core's 63-bit digits. The sign
  byte is 0 or 1. Wrap the FNV folds at `u32` before widening the result.
- Preserve `permanent_allocator()` versus `temporary_allocator()` versus
  `heap_allocator()`. Use `permanent_alloc_item(T)` for
  `permanent_alloc_item<T>()`. Preserve explicit allocator arguments and
  `defer`s; a borrowed string must outlive the use. Do not reset the whole
  temporary allocator in the translation of a local scratch guard. A
  single temporary buffer can use `make` and deferred `delete` with that
  allocator instead of translating `TEMPORARY_ALLOCATOR_GUARD` as a call.
- C++ methods use a first receiver argument; use the existing `Type_method`
  names. `InternedString.hash()` uses `interned_string_hash`. If a default
  argument is a constant, use the frozen Odin default. If it is a runtime
  expression, pass it explicitly at the omitted-argument calls (e.g.
  `add_global_entity(e, builtin_pkg.scope)`). Keep named proc groups for
  type-distinct overloads; never add a second stub for a forward declaration.

## Control flow and expressions

- `if (p)` is `if p != nil`; `if (!p)` is `if p == nil`. Test integer flags
  with `(flags & mask) != 0`; preserve full-mask tests. An absent pointer,
  empty string, empty container, and numeric zero are distinct tests.
- C++ binary `^` is Odin `~` for integers and `!=` for booleans. Use `&~`
  for AND with a complemented mask. Keep `a ? b : c` in Odin, or use a
  branch if there are additional statements.
- Keep numeric conversions separate from bit reinterpretations. Use an
  explicit numeric conversion for the former and equal-width `transmute`
  for the latter. Hexadecimal float literals use `u64_from_string` for
  the bits; they are not ordinary floating-point parses. Use `min(i64)`
  and `max(i64)` for the corresponding C++ limit constants.
- If an increment's value is used, explicitly retain the old or new value
  at the original evaluation point. For example `items[i++] = expr`
  evaluates the right-hand side first, then saves `i`, increments it,
  and assigns through the saved index. Do not increment if the containing
  `&&`/`||` arm was skipped. In an assignment condition, perform the
  assignment once and then test that same stored value. For short-circuit
  conditions, use nested `if`s if extracting it would otherwise evaluate
  the arm early.
- Odin by-value parameters are immutable. If C++ mutates a value parameter
  or takes its address, bind a writable local copy (`v := v`) at the
  appropriate scope. Do not substitute a copy for a reference parameter.
- Merge adjacent empty C++ `case` labels into one comma-separated Odin case.
  Use `#partial switch` for a deliberately incomplete enum switch, not
  an integer or rune switch. Remove
  a terminating C++ `break` if the Odin case already ends there; preserve
  early exits. Use explicit `fallthrough` only where C++ executes the next
  case body. `case_end` contains a break. Do not infer fallthrough from
  indentation or duplicate a case block.
- For a forward `goto` to a common suffix, put the preceding region in
  a labeled block and replace the jump with `break label`. For a backward
  retry jump, use a labeled loop with `continue label`, and a `break` at the
  original way out. Preserve scopes, initialization, and deferred work.
  For multiple crossing labels a small local state switch is acceptable
  only if the original transitions cannot be represented directly. Flag
  these cases for the stronger model; do not return early to avoid a jump.
- Translate non-capturing lambdas to local procedures. Pass captured
  values explicitly (mutable captures by pointer). If an actual stored
  callback outlives the source scope, reuse the callback data/allocator
  contract rather than taking the address of a stack local.
- Translate `defer (…)` to an Odin `defer` at the same scope and time.
  Beware switching from a C++ brace-delimited case or arm into a wider
  scope: an action deferred in the case must still run at its exit.
  Expand `ERROR_BLOCK()` to `begin_error_block()` followed by
  `defer end_error_block()` in that same scope.

## Diagnostics and synchronization

- Keep diagnostic text byte for byte except format-verb conversion:
  `%.*s, LIT(s)` becomes `%s, s`; `%i`, `%u`, `%ld`, `%lld`, `%zu` become
  `%d` with the corresponding signed or unsigned argument type. Preserve
  widths, padding, punctuation, indentation, newlines and `%%`. If `%.*s`
  intentionally prints a prefix rather than a whole `String`, slice to
  that byte count first. Convert `gbString` to its string view before `%s`;
  diagnostic format parameters still declared `cstring` accept literals.
- Forward variadic `args: ..any` through `..args` where the callee is
  variadic, or pass `args` to the `[]any` form. Use `core:c/libc` where
  upstream calls `strtod`. Keep `gb_string_append_fmt` for serialized
  `%.17g` values: pinned `gb` prints `f64(0.1)` as
  `0.10000000000000000`, which libc and Odin `fmt` do not reproduce.
  At C interfaces, use explicit `c.size_t` conversions for byte counts.
  To inspect the byte at a `cstring` end pointer, convert it to `[^]u8`
  and index byte 0. Do not replace file/byte offsets with line/column or
  vice versa.
- Translate `GB_ASSERT` and panic paths to assertions/panics; never turn
  them into silent filtering. Keep custom messages with the same format
  rules (for example via `fmt.assertf`). Evaluate computed message arguments
  such as `type_to_string` only inside the failure branch, as the C++ macro
  does.
- Preserve atomic operations with `core:sync`: an implicit atomic load,
  store or RMW maps to the corresponding default-order operation; carry
  explicit `.Relaxed`, `.Acquire` or `.Release` orders where present. For
  the atomic `InternedString` wrapper, load/store through its `.value`
  field. Match `fetch_add` with `atomic_add`, which returns the previous
  value. Check the original field declaration for implicit atomic reads
  and RMWs such as `Ast.viral_state_flags |= flags`.
  Keep the lock lifetimes. D6's task queue drains FIFO; do not call the
  worker synchronously at an enqueue site or add a blocking wait.

## Checks and handoff

1. Copy the frozen checker into your scratch directory. Edit only assigned
   procedures and their source-local declarations, and keep the original
   order. Request changes to shared types, signatures, or shims.
2. Wrap every command that runs code with `timeout -k 5s 300s`; investigate
   exit 124. Check the whole scratch package with `odin check <checker>
   -no-entry-point`. Record the initial full-body error count and each fix
   round for pilots.
3. Format with `odinfmt` and the `odinc2/odinfmt.json` config, re-check, and
   report the exact completed procedures, remaining errors if any, and
   translation issues the rulebook did not cover. A green check does not
   excuse dropping a branch, a comment, or a diagnostic.
4. Wave 2 fragments contain the completed procedures in manifest order.
   Hand back imports, file-scope declarations, and comments outside the
   procedure bodies separately; the stitcher copies only body text.

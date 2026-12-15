# Phase 0 corpus

Run the cases below in order from the enclosing `jit/` repository root. The
reference target is `linux_amd64`. Every accepting case requires exit 0 and
byte-identical semantics JSON. For the rejection cases, require a clean
compiler rejection and a diagnostic that explains the source error. Exact
diagnostic wording and JSON emitted on error are immaterial.

## Oracle and invocations

- Installed oracle: `/usr/bin/odin` → `/home/mlokis/odin/odin`;
  `odin version` reports `dev-2026-12-nightly:709b1cf` and `odin report`
  reports LLVM 20.1.8. With `ODIN_ROOT` unset, `odin root` reports
  `/home/mlokis/odin/`. The `base:` and `core:` inputs use those installed
  collections.
- The enclosing repository was `/home/mlokis/personal/odin/jit`, with
  `odinc2/` its own Git repository and `Odin/` at
  `709b1cf510c95f4890976aae2f57e06e2efde230`. `Odin/examples/` and
   `Odin/tests/` below are from that checkout. Its `base/` and `core/`
  compared equal to the installed copies.

Build the runner once if running cases in parallel:

```bash
scratch=$(mktemp -d /tmp/opencode/odinc2-corpus.XXXXXX)
diff_runner="$scratch/odinc2-diff"
timeout -k 5s 300s odin build odinc2/tools/diff "-out:$diff_runner"
export TMPDIR=/tmp/opencode
timeout -k 5s 300s "$diff_runner" \
  odinc2/corpus/empty -target:linux_amd64 -oracle:/usr/bin/odin -port:/usr/bin/odin
```

The runner reported identical output (265 bytes) for this command. Set
`-port:` to the built port for comparisons in Phase 5:

```bash
timeout -k 5s 300s odin build odinc2 "-out:$scratch/odinc2"
timeout -k 5s 300s "$diff_runner" core:fmt -no-entry-point \
  -oracle:/usr/bin/odin "-port:$scratch/odinc2"
```

Pass the checker
flags listed for each row (`-no-entry-point`, `-file` and repeatable
`-export-semantics-for:`). Use `-expect-rejection` for the rejection rows.
The runner checks that both compilers exit 1 and write diagnostics; read
the side-by-side output to confirm the diagnostics explain the source error.
Both output and diagnostics can contain absolute source paths.

```bash
oracle=/usr/bin/odin
root=$(timeout -k 5s 300s "$oracle" root)
timeout -k 5s 300s "$diff_runner" base:runtime -no-entry-point \
  "-export-semantics-for:${root%/}/base/runtime/core.odin"
timeout -k 5s 300s "$diff_runner" \
  Odin/tests/issues/test_issue_7708_mismatch -expect-rejection
```

Both compilers receive `-target:linux_amd64` (unless overridden),
`-no-escape-analysis -no-atomic-analysis -max-error-count:10000` and
`-export-semantics:json` with fresh output paths. Exit 124 is a timeout to
investigate.

## Ordered cases and oracle results

The runner compared the oracle against itself for every row below: all 30
accepting cases produced byte-identical exports and all five rejection cases
exited 1 on both runs with the indicated diagnostics.

| Input | Extra checker flags | JSON bytes |
|---|---|---:|
| `odinc2/corpus/empty` | — | 265 |
| `base:runtime` | `-no-entry-point` | 63 |
| `base:runtime` (export one runtime file) | `-no-entry-point "-export-semantics-for:${root%/}/base/runtime/core.odin"` | 71,882 |
| `odinc2/corpus/hello` | — | 504 |
| `core:bytes` | `-no-entry-point` | 128,368 |
| `core:strings` | `-no-entry-point` | 200,497 |
| `core:fmt` | `-no-entry-point` | 229,732 |
| `core:encoding/json` | `-no-entry-point` | 299,766 |
| `core:math/big` | `-no-entry-point` | 481,369 |
| `core:path/filepath` | `-no-entry-point` | 16,934 |
| `core:odin/parser` | `-no-entry-point` | 315,509 |
| `Odin/examples/all` | —; see vendor prerequisites below | 3,199 |
| `Odin/tests/internal` | `-no-entry-point` | 805,108 |
| `Odin/tests/issues/test_simple.odin` | `-file -no-entry-point` | 181 |
| `Odin/tests/issues/test_issue_3973_valid` | `-no-entry-point` | 13,090 |
| `Odin/tests/issues/test_issue_7708` | `-no-entry-point` | 12,408 |
| `Odin/tests/issues/test_issue_7429` | — | 678 |
| `Odin/tests/issues/test_issue_7260` | `-no-entry-point` | 399 |

The unfiltered runtime export has empty `files`, `types`, `entities` and
`exported` arrays. Keep that check and the explicitly filtered export: the
latter compares declarations and uses from a runtime source file.

Run these rejection cases next. They are drawn from the checker cases in
`Odin/tests/issues/run.sh`; the oracle exited 1 in each case.

| Input | Extra checker flags | Observed diagnostic |
|---|---|---|
| `Odin/tests/issues/test_issue_3973` | — | Wrong element type in a slice literal |
| `Odin/tests/issues/test_issue_7708_mismatch` | — | Could not determine or satisfy the polymorphic parameter type |
| `Odin/tests/issues/test_issue_global_when_cycle` | `-no-entry-point` | Contradictory global `when` conditions |
| `Odin/tests/issues/test_issue_8258` | — | `@(test)` procedures must be declared at file scope |
| `Odin/tests/issues/test_issue_nesting_limit` | — | Syntax error with a source position: code nested too deeply |

The first four wrote partial JSON despite rejecting; the nesting-limit case
did not write JSON. The nesting limit is an oracle parser check; if
`core:odin/parser` does not report it, apply the plan's D2 caveat for
C++-parser-only diagnostics.

Finish with these accepting cases:

| Input | Extra checker flags | JSON bytes |
|---|---|---:|
| `Odin/tests/core/compress.odin` | `-file -no-entry-point` | 176 |
| `Odin/tests/core/speed.odin` | `-file -no-entry-point` | 173 |
| `Odin/tests/core/bytes` | `-no-entry-point` | 38,960 |
| `Odin/tests/core/compress` | `-no-entry-point` | 1,385,782 |
| `Odin/tests/core/math/big` | `-no-entry-point` | 658,977 |
| `Odin/tests/core/math/linalg` | `-no-entry-point` | 29,992 |
| `Odin/tests/core/odin` | `-no-entry-point` | 52,431 |
| `Odin/tests/core/crypto/noise` | `-no-entry-point` | 32,862 |
| `Odin/tests/core/crypto/wycheproof` | `-no-entry-point` | 167,509 |
| `Odin/tests/core/crypto/x509_limbo` | `-no-entry-point` | 23,627 |
| `bac` | `-no-entry-point` | 405,155 |
| `odinc` | — | 423,691 |

## Prerequisites and scope

- **`examples/all`:** The stock installed root rejected this input with
  compile-time panics for missing `kb_text_shape`, `cgltf`, `stb`, and
  `miniaudio` archives. This is a prerequisite failure, not a negative test.
  The full input passed after building those archives in a scratch copy of
  the vendor tree, using the installed `base` and `core` via symlinks.
  Using a scratch root with copies of all three collections also worked;
  default-thread and `-thread-count:1` exports matched at 3,199 bytes.
  The following reproduces the symlink setup with a C compiler and `ar`:

  ```bash
  examples_root=$(mktemp -d /tmp/opencode/odinc2-examples.XXXXXX)
  timeout -k 5s 300s bash -ec '
    installed=$1
    export ODIN_ROOT=$2
    ln -s "$installed/base" "$installed/core" "$ODIN_ROOT/"
    cp --reflink=auto -a "$installed/vendor" "$ODIN_ROOT/vendor"
    for build in vendor/stb/src/build_stb.sh vendor/cgltf/src/build_cgltf.sh \
                 vendor/miniaudio/src/build_miniaudio.sh \
                 vendor/kb_text_shape/src/build_unix.sh; do
      sh "$ODIN_ROOT/$build"
    done
  ' bash "${root%/}" "$examples_root"
   ODIN_ROOT="$examples_root" TMPDIR=/tmp/opencode timeout -k 5s 300s \
     "$diff_runner" Odin/examples/all -target:linux_amd64 \
    -oracle:/usr/bin/odin -port:/usr/bin/odin
  ```

- **Upstream test entry points:** This corpus uses `check`, not the upstream
  `test`/`build`/`run` workflow. The issue and core aggregate files select
  imports, but semantics export covers the command-line package. Standalone
  test packages provide exports for their own declarations. The tests'
  runtime behavior and fixture downloads are outside this corpus.
- **Test mode dependency:** `Odin/tests/core/normal.odin -file -no-entry-point`
  and a directory-level `check` of `Odin/tests/core` both rejected because the
  channel tests reference `chan.__try_select_raw_pause`, which is only
  declared under the built-in `ODIN_TEST`. `-define:ODIN_TEST=true` was unused
  and did not fix the check. The core rows above are the check-compatible
  selection.
- **Deferred analyses:** Do not treat every package under `tests/issues` as
  accepting or rejecting based on its directory name. For example,
  `test_issue_soa_slice_escape` and `test_issue_atomic_orderings` both exited
  0 under the fixed Phase 0 flags; upstream expects escape errors and atomic
  warnings respectively. The corpus uses explicit inputs and expectations.

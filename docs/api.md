# CLI reference

wavewait is a command line tool, not a library. The binary is `build/wavewait`; `pixi run check` builds it.
Every command prints to stdout. The only file the binary writes is the `--html` page.

## Exit codes

| code | meaning |
|---|---|
| 0 | done |
| 1 | a `FAIL ...` line: a usage error (`FAIL args: ...` and the usage line), a missing or unreadable input (`FAIL input: ...`), no matching dispatch or trace, or a broken `budget` rule |
| 2 | `wavewait sim` (blocked, see `W7-blocked.md`) |
| 3 | `FAIL walk`: the walk lost alignment (`mism` > 0), so the numbers are not trusted. `--allow-mism` prints them anyway, with `WARN` |

No Mojo trace reaches the user. A command line that the parser does not know is `FAIL args:` (an unknown flag, a flag
without its value, a value that is not a number where one is wanted, a missing or extra argument, two outputs in one
run) and exit 1, before any file is read. An error that Mojo still raises prints `FAIL <message>` and exits 1.
With `--json`, a `FAIL` line is still text on stdout and the exit code is the verdict; a broken `budget` rule
and an `app` list with `mism` > 0 print their JSON first (the `app` list then exits 3 without the text line).

## Inputs

- **Capture dir** (`DIR`): `blob_N.bin` files and `pcmap.tsv`. `tools/from-att.sh` makes it from a rocprofv3 ATT run.
  `--by-line` and `--json` also read `DIR/codeobj.out`. A missing dir, `pcmap.tsv` or `blob_0.bin` is
  `FAIL input: no pcmap.tsv in DIR (make it with tools/from-att.sh, or use: wavewait app RUNDIR)` and exit 1.
- **Run dir** (`RUNDIR`): the `-d` directory of one `rocprofv3 --att` run (`app`, `diff --kernel`, `diff --dispatch`),
  or of one `--kernel-trace --output-format csv` run (`rank`). `app` needs `/usr/bin/llvm-objdump` and says so
  (`FAIL input: ...`) when it is missing.

## wavewait

### `wavewait [table] DIR [flags]`

One stall table for a capture dir: pc, average and maximum cycles since the wave's previous packet, waves, text.
`table` is optional: `wavewait DIR` does the same. With no argument it prints
the usage text (as `--help` prints it) and exits 1. Output file: none, except `--html`.
The flags may come before or after `DIR`. A flag that is not in the table below is `FAIL args: unknown flag X`.

Output flags. Use one per run: two outputs are `FAIL args: --hints and --loops are two outputs, give one` (exit 1).
`--json` is not a second output: it is the JSON form of the output next to it (below); only `--json` with `--html`
is a clash.

| flag | output |
|---|---|
| `--top N` | rows to print, default 10; `--top 0` prints every row. It cuts an `app` dispatch table and every `--causes` table to the N costliest rows and ends on the cause summary. The plain table of a capture dir stays whole; N there sizes the ranking below it |
| `--causes` | moves each wait's cost onto the `s_waitcnt` or `s_barrier` that held the wave and labels each row with a cause. The cause is decided per issue (a wave's first issue `wave start`; a wait keeps its counter; 8 charged cycles or less `issue`; 150 or more on a pc that starts or crosses a 128 B code line `fetch`; `issue wait` when other waves of the traced SIMD issued in half the cycles since this wave's last issue; else the text label), and a row takes the cause holding most of its cycles (README `### --causes`). Total cycles stay the same |
| `--json` | rows, totals, causes and classes as JSON with stable keys (see below) |
| `--by-class` | charged cycles, share and issues per wave, per instruction class (vmem load, vmem store, smem, lds, waitcnt by counter, spill = `scratch_*` plus `v_readlane`/`v_writelane`, barrier = `s_barrier`, VALU, ...) |
| `--by-line` | cost per source line (DWARF; build the kernel with `-g`) |
| `--hints` | fix hints from the measured gfx1100 timing: hoist, empty wait, VOPD pair, LDS bank, and `divergent` (`ran A..B times per wave, taken C..D`: executions are taken plus not taken) |
| `--exposed` | rows by exposed cycles (the traced SIMD's idle cycles), then occupancy. Uses `--top` |
| `--loops` | charged cycles per innermost loop; a poll loop is flagged `spin`. Uses `--top` |
| `--html OUT` | writes a self-contained per-wave timeline page to `OUT` (at most 64 lanes) and prints `wrote OUT (N lanes, M bars)` |
| `--allow-mism` | print a walk with `mism` > 0 (with `WARN`) instead of `FAIL walk` and exit 3 |
| `--watts W`, `--mhs M`, `--tok-s T` | the numbers of the energy lines of `--exposed` and `--by-class`; each wants a number |

Warnings printed after a table: `WARN N packets matched no instruction class` (alignment suspect) and
`WARN N of M waves never ended` (the trace stopped early; the totals cover only what it holds).

**JSON.** The table object keeps its keys in this order: `dir`, `waves`, `grand`, `exposed`, `idle`, `tail`, `span`,
`rows` (each `pc`, `text`, `waves`, ...), `causes`, `classes`; then `schema` (1), `kernel`, `mism`, `open`,
`first_mismatch`, `functions` (charged cycles per function of the code object). With `--hints`, `--loops`,
`--exposed` or `--by-line` the same object gains one more key at the end: `hints`, `loops` (with `loops_outside` and
`loops_spin`), `exposed_rows` or `lines`. `--top N` limits `loops` and `exposed_rows`.

```
$ wavewait fixtures/saxpy_cu --exposed --top 1 --json
{ "dir": "fixtures/saxpy_cu", "waves": 4, "grand": 12897, ..., "schema": 1, "kernel": "", "mism": 0, "open": 0,
  "first_mismatch": "", "functions": {},
  "exposed_rows": [ {"pc": 6400, "charged": 3537, "exposed": 883, "overlap": 75, "cause": "wave start", "text": "s_clause 0x2"} ] }
```

### `wavewait app RUNDIR [--top N] [--json]`

One summary row per dispatch of a rocprofv3 ATT run: kernel, cycles, waves, top cause, `open`, `mism`, dispatch number.
After the `N dispatches, C cycles` line it adds `K of M dispatches had no wave on the traced CU: the grid did not reach it
(launch 192 or more workgroups)` when K > 0. `--top N` shows the N costliest dispatches by cycles (`--top 0`: all, by
cycles); without it the rows are in dispatch order. Exit 1 with `FAIL app: no dispatch in RUNDIR`. Exit 3 if any dispatch
has `mism` > 0 (unless `--allow-mism`). Only `--top`, `--json` and `--allow-mism` are flags of the list.

```
$ wavewait app fixtures/app --json
{ "schema": 1, "dir": "fixtures/app",
  "dispatches": [ {"kernel": "saxpy", "cycles": 38743, "waves": 8, "top_cause": "wave start", "open": 0, "mism": 0, "dispatch": 1},
                  {"kernel": "__amd_rocclr_fillBufferAligned", "cycles": 0, "waves": 0, "top_cause": "-", "open": 0, "mism": 0, "dispatch": 2} ],
  "count": 2, "cycles": 38743, "no_wave": 1, "mism_dispatches": 0 }
```

### `wavewait app RUNDIR (--dispatch N | --kernel PREFIX) [flags]`

The full analysis of one dispatch, walked against its own code object. Takes every output flag above, `--json` included
(the table object, with `kernel` set). `--kernel` matches the start of the kernel name as `app` prints it. The selector
must match exactly one dispatch; otherwise `FAIL app: N dispatches match (want exactly 1; add --dispatch N)` and exit 1.
`--dispatch` and `--kernel` need their value (`FAIL args: --dispatch needs a value`).

### `wavewait rank RUNDIR [--top N] [--stages FILE] [--wide] [--json]`

Every kernel of a whole process, from the `*_kernel_trace.csv` of a `rocprofv3 --kernel-trace --output-format csv` run:
share, ms, dispatches, average us, and `mid` (the iteration to give `--kernel-iteration-range` for a warm capture).
Default `--top 20`. `--stages FILE` adds per-stage rows from a stage file that `tools/comfy_stages.py` writes.
Kernel names are cut to the terminal width (`ioctl` on stdout, else `$COLUMNS`, else 120) with `...` in the middle;
`--wide` and `--json` keep the full name.
Exit 1 with `FAIL rank: ...` when `RUNDIR` has no `*_kernel_trace.csv`, a csv lacks `Kernel_Name`, `Start_Timestamp` or
`End_Timestamp`, or the stage file is empty. Recipe: `pytorch.md`.

```
$ wavewait rank fixtures/rank --top 1 --json
{ "schema": 1,
  "kernels": [ {"name": "Cijk_Ailk_Bljk_SB_MT128x64x8_...", "share": 66.2, "ms": 3.0, "n": 5, "avg_us": 599.6, "mid": 3} ],
  "dispatches": 60, "kernel_count": 10, "kernel_ms": 4.5, "span_ms": 5.1,
  "busy_ms": 4.5, "window_ms": 5.1, "idle_percent": 10.3, "stages": [] }
```

### `wavewait diff A B [--top N] [--by-class] [--json]`

Two capture dirs, aligned by instruction text (LCS): per-row delta, cause shift, `+` and `-` rows, total cycles.
Prints every row unless `--top N` is given. `--json` prints the same as JSON.

### `wavewait diff RUN_A RUN_B (--kernel PREFIX | --dispatch N) [--top N] [--by-class] [--json]`

The same for one dispatch of two ATT run dirs; one selector for both sides. Prints the N rows that moved the most
cycles (`dcycles`; default 20, `--top 0` = all), the class table (with `--by-class`), the cause table (cycles A, B,
shift) and `total cycles A -> B`. Above 4M cells the alignment is Hirschberg's, which needs linear memory;
`WAVEWAIT_ALIGN_CELLS` changes that limit. With fewer than two dirs it prints
`FAIL args: missing B` and the usage line `usage: wavewait diff A B [--kernel PREFIX | --dispatch N] [--top N] [--by-class] [--json] [--allow-mism]`, and exits 1.
Exit 3 on a walk with `mism` > 0.

### `wavewait budget FILE DIR [--json]`

Gate a capture. `FILE` holds one rule per line; `#` starts a comment:

```
cycles N          # max total charged cycles
exposed N         # max exposed cycles
cause NAME PCT    # max share of one cause in percent; NAME may contain spaces
```

For each broken rule it prints `OVER <rule> (have N)`, then exits 1. When no rule breaks it prints
`ok budget: N cycles within FILE` and exits 0. A missing `FILE` is `FAIL input: no budget file FILE`; an unknown rule
is `FAIL budget: unknown rule ...` (exit 1). Exit 3 on a walk with `mism` > 0.
`--json` prints every rule with its limit and what the capture has, and the verdict, and still exits 1 on `over`:

```
$ wavewait budget fixtures/budget/saxpy_cu.budget fixtures/saxpy_cu --json
{ "schema": 1, "file": "fixtures/budget/saxpy_cu.budget", "dir": "fixtures/saxpy_cu",
  "rules": [ {"rule": "cycles 12897", "limit": 12897, "have": 12897, "over": false}, ... ],
  "verdict": "ok" }
```

### `wavewait occ CODEOBJ [--json]`

One line per kernel of a code object: `N limit name`. `N` is the waves per SIMD the kernel allows; `limit` is
`vgpr`, `lds` or `waves` (LLVM's rules). Exit 0. A missing file, a missing `/usr/bin/llvm-readelf` or a file with no
kernel is `FAIL input: ...` and exit 1.

```
$ wavewait occ fixtures/occ/occ-cu.co --json
{ "schema": 1, "kernels": [ {"name": "_Z1kILi4ELi0EEvPfPKf", "waves": 16, "limit": "waves"}, ... ] }
```

### `wavewait -h | --help | help`

Prints the usage of every subcommand and flag and exits 0. `wavewait` with no argument prints the same text and exits 1.

### `wavewait phone OUT` · `phone-diff OLD NEW` · `phone-budget OUT FILE`

Phone GPU captures from `scripts/ww-phone` (no SQTT on a phone: one cause per kernel, not per instruction). `OUT` holds
`counters.tsv`, `list`, `run.txt` (and `causes.tsv` on Mali, else `assets/adreno-causes.tsv` maps the counters).
`--json` on each prints the same numbers as JSON (the text is unchanged); the flag is never read as a directory.
A `share` is the percent the text table prints, with its decimal.

| command | output | exit |
|---|---|---|
| `phone OUT [--json]` | the cause table (alu, mem, fetch, efu, branch, wait, ls, tex: share and cycles per us) and `top cause: NAME -> advice` | 0; 1 `FAIL ...` |
| `phone-diff OLD NEW [--json]` | kernel time and per-cause cycles of NEW against OLD | 0; 1 `FAIL ...` |
| `phone-budget OUT FILE [--json]` | rules `us N [+P%]`, `cycles N [+P%]`, `cause NAME P`; one `OVER ...` line per broken rule | 0 all met; 1 any `OVER` |

```
$ wavewait phone fixtures/oneplus-alu --json
{ "schema": 1, "capture": "fixtures/oneplus-alu", "kernel_us": 4237, "busy_cycles": 4033513,
  "causes": [ {"name": "alu", "share": 64.0, "cycles_per_us": 1595}, ... ],
  "top_cause": "alu", "advice": "ALU bound: cut instructions per element (...)" }
$ wavewait phone-diff fixtures/oneplus-alu fixtures/oneplus-stream --json
{ "schema": 1, "old": "fixtures/oneplus-alu", "new": "fixtures/oneplus-stream",
  "kernel_us": {"old": 4237, "new": 4807}, "busy_cycles": {"old": 4033513, "new": 2401037},
  "causes": [ {"name": "alu", "share": {"old": 64.0, "new": 19.5}, "cycles_per_us": {"old": 1595, "new": 136}}, ... ] }
$ wavewait phone-budget fixtures/oneplus-alu fixtures/oneplus-alu/kernel.budget --json
{ "schema": 1, "capture": "fixtures/oneplus-alu", "file": "fixtures/oneplus-alu/kernel.budget",
  "rules": [ {"rule": "us 4500 +40%", "limit": 6300, "have": 4237, "over": false}, ... ], "verdict": "ok" }
```

### `wavewait sim`

Blocked. Prints a message and exits 2.

## Environment variables of wavewait

| variable | effect |
|---|---|
| `WAVEWAIT_ALIGN_CELLS` | cell count above which `diff` uses the linear-memory alignment (default 4194304) |
| `WAVEWAIT_PACKETS=W` | debug: print every issue of wave slot W (`all`: of every walked wave, plus a `WAVE` line per wave start): time, slot, cycles since the wave's last issue, charged cycles, pc, size, op, class, text; `MISS` marks lost alignment. No packet cap |
| `WAVEWAIT_ONLY=W` | check: walk one wave slot only |

## Scripts

| command | one line | exit | output files |
|---|---|---|---|
| `tools/att-capture.sh RUNDIR -- CMD [ARGS...]` | a guarded `rocprofv3 --att` capture of CMD: buffer cap, hang watcher, timeout, and a verdict from `wavewait app RUNDIR` (`att: K of N dispatches have waves on CU 3; none: ...`, or `FAIL att: N dispatches, 0 with a wave on CU 3` when the grid never reached it) | 0 ok; 1 `FAIL att: ...`; 2 usage | `RUNDIR` (new or empty) and `RUNDIR.log` |
| `tools/att-warm.sh RUNDIR -- CMD [ARGS...]` | the hottest kernel of CMD (`ATT_KERNEL` picks another) captured at its middle iteration, so it runs warm: pass 1 `rocprofv3 --kernel-trace` + `wavewait rank`, pass 2 `att-capture.sh` with `--kernel-iteration-range [mid-mid]`; one gpu-wait job; prints `warm: KERNEL iteration MID of N` | 0 ok; 1 `FAIL warm: ...` or `FAIL att: ...`; 2 usage | `RUNDIR`, `RUNDIR.rank` (kernel trace), `RUNDIR.rank.log` |
| `tools/check-live-gpu.sh [saxpy\|empty\|probes\|warm ...]` | the GPU side on this machine: a saxpy capture against AMD's decoder, a grid-1 `run_hsaco` refused, the 14 probes launched by their headers, a warm capture against the kernel trace; one PASS or FAIL line per step and per probe | 0 every step passed; 1 any `FAIL`; 0 `PENDING` (`LIVE_GPU=0` or `doctor.sh` fails: not a pass) | `.work/live-gpu/` |
| `tools/from-att.sh RUNDIR OUT [CODE_OBJECT_ID]` | turn an ATT run into a capture dir; code object id defaults to 2 | 0 ok; 1 `FAIL att` or `FAIL code object` | `OUT/blob_N.bin`, `OUT/pcmap.tsv` |
| `tools/run_hsaco KERNEL.hsaco SYMBOL GRID BLOCK [BYTES\|iN ...]` | launch one kernel of a gfx1100 code object through HIP. `GRID` and `BLOCK` are `x[,y[,z]]`; a number is a device buffer of that many bytes (filled with 1.0f); `iN` is an int32 value | 0 ok; 1 `FAIL ...`; 2 usage | none (prints the first 4 floats of each buffer) |
| `scripts/ww-phone DEV OUT K.cl [N] [MB]` | record an OpenCL kernel's GPU counters on an attached phone over adb, no root; `DEV` is `oneplus`, `xiaomi`, `flip`, `samsung` or any adb serial (an Adreno 6xx to 8xx or Mali phone: `FAIL device: ... no Adreno or Mali counter path` otherwise; `WW_RESOLVE_ONLY=1` prints serial, psn, gen and lock and stops); `K.GEN.cl` and `K.adreno.cl` / `K.mali.cl` next to `K.cl` win on that GPU | 0 ok; 1 `FAIL ...`; 2 usage | `OUT/` |
| `scripts/ww-phone-race DEV OUT ROUNDS ARMS.tsv` | kernel variants interleaved per round: best and median us, checksum, instructions | 0 ok; 1 `FAIL ...` | `OUT/race.tsv` |
| `scripts/ww-phone-ab OUT ARMS [ROUNDS] [SUS]` | A/B of kernels where no counter is readable (`DEV=xiaomi\|flip`): GPU event time, checksum, output hash, optional sustained run with battery W | 0 ok; 1 `FAIL ...` | `OUT/` |
| `scripts/ww-phone-sustain DEV OUT K.cl [SECS] [N] -- ARGS` | a 60 s run: runs/s first against last 10 s, battery W, mJ per run (`DEV` as `ww-phone`; the PMIC zones are the OnePlus ones) | 0 ok; 1 `FAIL ...` | `OUT/` |
| `scripts/ww-perfetto DEV OUT K.cl` · `scripts/ww-ablate DEV OUT K.cl` | vendor GPU counters under Perfetto; per-line cost by re-recording with each body line removed | 0 ok; 1 `FAIL ...` | `OUT/` |
| `scripts/check-live-phone.sh [DEV] [freeze]` | re-record the probes on an attached phone (`DEV` a nickname or an adb serial; the probe set follows the GPU family: a6xx and Mali record and assert causes, a7xx and a8xx run only) and check each top cause; `PENDING` when no usable entry is attached |
| `scripts/ww-adb` | sourced by the phone scripts: `ww_resolve DEV` (only entries in state `device`, merged by `ro.serialno`, USB first), `ww_lock` (`~/.cache/corewait/phone-<ro.serialno>.lock`, `WW_LOCK_DIR` moves it), `ww_adb`, `ww_host` | n/a | none |
| `checks/capture.sh` | CPU only: the capture verdict, `att-warm.sh` and the phone resolver and locks, against a stub adb (`fixtures/phone-dev`) and fake rocprofv3 programs; `SCRIPTS=DIR TOOLS=DIR` points it at another tree | 0 ok; 1 any `FAIL` | `.work/capture-check` | 0 pass; 1 `FAIL ...` | `.work/` |
| `tools/doctor.sh` | one line per need: binary built, `llvm-objdump`, `rocprofv3`, decoder library, `/dev/kfd`, a gfx1100 GPU | 0 all ok; 1 any `FAIL` | none |
| `tools/att-audit.sh RUNDIR...` | re-walk ATT runs and compare each dispatch with AMD's decoder (`OLD=path` adds an older binary's cycles) | 0 ok; 1 any failure | none |
| `tools/perf-receipt.sh RUNDIR...` | wall time and peak RSS of `app` per run dir | 0 ok; 1 no binary | none |
| `tools/torch-e2e.sh [PYTHON]` | the PyTorch recipe of `pytorch.md` on the GPU | 0 ok; 1 `FAIL ...` | `.work/pt/e2e` |
| `probes/build.sh [OUTDIR] [NAME...]` | assemble the probes to `.hsaco` (`PF=1..3` sets icache's prefetch distance; `LLVM=dir` picks clang and ld.lld) | 0 ok; 1 `FAIL build` | `OUTDIR/NAME.{o,hsaco,err}`, default `build/probes` |
| `probes/verify.sh` | build every probe and compare with `probes/golden/` | 0 ok; 1 any `FAIL` | `.work/probes-build` (`OUT=dir` changes it) |
| `./check.sh` | the CPU-only gate, also `pixi run check` | 0 pass; 1 `FAIL ...` | `.work/check.ok` receipt |

`att-capture.sh` environment: `ATT_CU` (default 3), `ATT_SE_MASK` (0x1), `ATT_DECODER_DIR`, `ATT_BUFFER` (bytes;
above 256 MB needs `ATT_BUFFER_OK=1`), `ATT_TIMEOUT` (300 s), `ATT_KERNEL` (a kernel-name regex), `ATT_ROCPROF`,
`ATT_EXTRA` (more rocprofv3 flags), `ATT_SLIM=1` (delete AMD's decoded per-wave JSON after the capture),
`ATT_NO_GPU_WAIT` (skip the `gpu-wait` wrapper), `ATT_MEM` (GB of RAM reserved on the gpu-wait job, default 8), `ATT_VERDICT=0`
(no verdict from `wavewait app` after the capture), `WAVEWAIT` (the binary the verdict and `att-warm.sh` run). `att-warm.sh` takes the same
variables; `ATT_EXTRA` goes to both of its passes.

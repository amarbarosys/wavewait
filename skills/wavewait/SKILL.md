---
name: wavewait
description: Per-instruction stall profiling of a gfx1100 (RX 7900 XTX) GPU kernel from a real SQTT thread trace. Capture with rocprofv3 ATT, then rank the kernels of a process, print a stall table with causes, source lines and hints, diff two captures, gate a cycle budget, and write an HTML wave timeline. Use when a kernel on the 7900 XTX is slower than expected, before and after every kernel edit, or to gate kernel performance in a check.
---

# wavewait

Measured, not modelled: which instruction each wave waited on, for how many cycles, and why.
`README.md` has the command table, `docs/api.md` every flag and exit code, `docs/design.md` the data flow.

## When to use

- A kernel on the 7900 XTX is slower than its roofline or than a reference kernel.
- Before and after every kernel edit. Judge the edit by `diff`, not by end-to-end time alone.
- To keep a win: put a `budget` file in the kernel repo's check.

Not for CPU kernels (use `perf`), or a noisy machine (fix the clocks first). Per-instruction SQTT is gfx1100 only; phone
GPUs (Adreno, Mali) get per-kernel causes instead, see "Phone GPUs" below.

## Install from a clone

```bash
git clone https://github.com/amarbarosys/wavewait && cd wavewait
pixi run check            # builds build/wavewait, then runs the CPU-only gate
tools/doctor.sh           # what this machine still needs to capture, with the fix
```

Needs Mojo (pinned in `pixi.toml`), system `/usr/bin/llvm-objdump`, `llvm-dwarfdump` on `PATH`, and for captures
ROCm's `rocprofv3` plus AMD's `librocprof-trace-decoder.so` (`ATT_DECODER_DIR`). Copy or symlink `skills/wavewait`
into the agent's skills directory.

## The 5 commands

```bash
# 1. capture (192+ workgroups: only CU 3 is traced); writes RUNDIR and RUNDIR.log
tools/att-capture.sh .work/att/run -- ./my_app
# 2. which kernel (one row per traced dispatch)
build/wavewait app .work/att/run
# 3. where and why: stall table with causes, then source lines and hints
build/wavewait app .work/att/run --dispatch 1 --causes --top 10
build/wavewait app .work/att/run --dispatch 1 --by-line        # kernel built with -g
build/wavewait app .work/att/run --dispatch 1 --hints
# 4. after the edit, capture again and diff the one dispatch
build/wavewait diff .work/att/run .work/att/run2 --dispatch 1
# 5. lock the win
build/wavewait budget kernel.budget .work/att/k     # k = tools/from-att.sh RUNDIR OUT; exit 1: OVER <rule> (have N)
```

A budget file holds `cycles N`, `exposed N` and `cause NAME PCT` lines. For a whole process (PyTorch, an engine),
run `rocprofv3 --kernel-trace --output-format csv`, then `build/wavewait rank RUNDIR` to pick the kernel and the
iteration (`mid`) for `--kernel-iteration-range`. See `docs/pytorch.md`.

A code object with no host program: `tools/att-capture.sh RUN -- tools/run_hsaco k.hsaco SYMBOL 192 256 4096 4096`.

A warm capture of the hottest kernel in one command: `tools/att-warm.sh RUN -- CMD` runs `rank` first, then traces that
kernel's middle iteration and prints `warm: KERNEL iteration MID of N` (`ATT_KERNEL=REGEX` picks another kernel).
`att-capture.sh` ends with a verdict from `wavewait app`: `att: K of N dispatches have waves on CU 3; none: ...`, or
`FAIL att: N dispatches, 0 with a wave on CU 3` (exit 1: the grid did not reach it). `tools/check-live-gpu.sh` re-proves
the capture path on the GPU (saxpy, grid 1 refused, the 14 probes, a warm capture; `PENDING` without a GPU).

## Gotchas

- `--gui` draws the causes and costliest rows in a window (needs a GPU and a display) through `build/wavewait-gui`, built
  only when `mojo-imkit` is checked out next to the repo. For an agent the text and `--json` output are the interface.
- **One workgroup traces nothing.** ATT sees only workgroups that land on CU 3. Launch 192 or more.
- **Read `mism` and the `WARN` lines before any verdict.** A walk that lost alignment prints a confident table.
  wavewait exits 3 with `FAIL walk`; `--allow-mism` shows it anyway. `open` > 0 means the trace stopped early.
- **Raw table versus `--causes`.** In the raw table a wait's cost shows on the instruction after it. `--causes`
  moves it onto the `s_waitcnt` or `s_barrier` that held the wave. Cycles stay the same.
- **Causes are decided per issue.** `issue wait` = other waves of the traced SIMD kept it busy (the other SIMDs are not
  in the trace); `valu dep`, `salu dep`, `lds queue`, `vmem issue` are latency labels from the text, not a proven
  dependency. `WAVEWAIT_PACKETS=all` dumps every walked issue to check a label by hand.
- **`divergent` reads `ran A..B times per wave, taken C..D`**: waves that ran a branch a different number of times.
- **Every output has `--json`** (table, `--hints`, `--loops`, `--exposed`, `--by-line`, `app`, `rank`, `occ`,
  `budget`, `phone`, `phone-diff`, `phone-budget`); an unknown flag or a bad value is `FAIL args`, exit 1. Scripts read
  `rank --wide` or `--json`: the text cuts long kernel names.
- **A hint is a lead, the diff after the edit is the verdict.**
- **The first dispatch of a kernel runs at cold clocks.** Run a second of other GPU work first, or trace a later
  dispatch: `tools/att-warm.sh` does it, or `ATT_EXTRA="--kernel-iteration-range [N-N]"` by hand.
- **Do not raise `ATT_BUFFER` above 256 MB.** rocprofv3 fails to create the packet and then hangs the GPU;
  `att-capture.sh` refuses without `ATT_BUFFER_OK=1` and kills a hung capture.
- **Test grids are too small.** A unit-test launch leaves most dispatches with 0 waves on CU 3. Profile a
  bench-sized launch.
- **`--by-line` needs `-g`** on the kernel build.
- **Several dispatches in one `from-att.sh` capture dir are merged.** Prefer `app RUNDIR --dispatch N`.
- **`wavewait sim` is blocked** (exit 2). There is no prediction without the GPU.
- Peak memory is small (24 MB on an 11 MB trace), but `--by-line` starts an `llvm-dwarfdump` child.

## Phone GPUs

No SQTT on a phone: counters give a cause per kernel, not per instruction. Needs `adb` and the NDK; never write
`/sys/class/kgsl/*` (it reboots some phones) and run every adb call under `timeout`. Rules: "Safety rules" in `docs/DEVICES.md`.

```bash
scripts/ww-phone DEV OUT K.cl [N] [MB]        # OpenCL kernel; DEV = nickname (oneplus, xiaomi, flip, samsung) or adb serial; then: build/wavewait phone OUT
build/wavewait phone-diff OLD NEW             # kernel time and per-cause cycles, NEW against OLD
build/wavewait phone-budget OUT FILE          # "us N" and "cause NAME P" caps; exit 1 with OVER lines
scripts/ww-phone-race DEV OUT ROUNDS ARMS.tsv # kernel variants interleaved per round: best/median us, checksum
scripts/ww-phone-ab OUT ARMS [ROUNDS] [SUS]   # where no counter is readable (xiaomi Adreno 840, DEV=flip Adreno 730)
```

Compare variants only inside one race (GPU clocks drift between sessions). Devices, results and the per-GPU kernel
picks: `docs/DEVICES.md`. `scripts/ww-adb` resolves `DEV` for every phone script: only entries in state `device`, entries of one
phone merged by `ro.serialno` (USB first), one lock `~/.cache/corewait/phone-<ro.serialno>.lock` per phone; a phone with
neither `/dev/kgsl-3d0` nor `/dev/mali0` ends in `FAIL device: ... no Adreno or Mali counter path`. `WW_RESOLVE_ONLY=1` prints
serial, psn, gen and lock and stops. `scripts/check-live-phone.sh DEV` (a nickname or a serial) re-checks a phone, `PENDING` when absent.

## Gate

```bash
rm -f .work/check.ok; pixi run check     # CPU only; prints "ok wavewait: ..." and exits 0
```

The check keeps a receipt in `.work/check.ok` per tree and Mojo version. Delete it to force a re-run.

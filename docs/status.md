# status

- 2026-10-21: run_hsaco + stalls work on the 7900 XTX for a hipcc saxpy (-mcumode), fixture committed.
- 2026-10-26: rocprofv3 ATT capture (`tools/att-capture.sh`, hang-proof) for any HIP program: WGP mode,
  any grid, scalar args. App mode, diff of two run dirs, `--by-class`, `--loops`, budget gate.
- 2026-10-29: builds on Mojo 1.2.0. Mojo kernels captured through `examples/dump_*.mojo` + `.co`.
- 2026-10-30: AMD's decoder as oracle (`tools/amd_oracle.py`); traced SIMD found from the trace (was SIMD 0: wrong
  on loops); `--exposed`, occupancy + `wavewait occ`, `divergent` hint; walk 2x faster.
- 2026-10-30: `tools/att-audit.sh` re-walked 139 dispatches in 30 ATT runs on this machine: 133 agree with AMD's
  decoder; 4 changed under the SIMD fix (2 kinestride `smooth`, doc corrected in kinestride `5284961`).
- 2026-10-30 (later): app mode takes the traced SIMD and the dispatch's waves from rocprofv3's filenames.json;
  the oracle checks issues per wave against AMD's per-wave files (code.json maps only part of a Mojo kernel).
  Exact per wave on kinestride smooth u0/u1, ssm_conv, app_div.
- 2026-10-30 (fix): SQTT NEW_PC (0b0100001) is 64 bits as AMD's decoder reads it, not the 72 an earlier decoder assumed; a
  TS_DELTA_OR_MARK with rt set adds no delta (AMD gfx11parser.h). att6/att11 mega now agree with AMD: every
  packet time of all 4 waves equals AMD's issue + stall (att6 3.7-4.1 M per wave), 132.3 M / 109.0 M cycles.
- 2026-10-30 (att4): a wave's walk stops at its first packet that fits no instruction, as AMD's stitcher does.
  On att4 mega the GPU preempted the waves (CWSR): the save trap handler's packets (pcs outside the code) came
  3.2 M cycles after the last real issue. att-audit 136/136 ok; att4 4127 139.9 M -> 127.0 M cycles.
- Open: `wavewait sim` blocked (docs/W7-blocked.md).
- 2026-10-30 (use): on mojo-baro mega11 (att11) wavewait's --exposed ranking found the delta-scan grid barrier
  (64 of 96 blocks idle); mojo-baro 1d89111 moved the z projection there: +1.7% tok/s (Mojo 1.1), +2.7% (1.2),
  ids 20/20. Open there, not here: Mojo 1.2 codegen makes the kq megakernel 13% slower.
- 2026-10-30 (PyTorch): SQTT capture of a torch ROCm process works, warm (`docs/pytorch.md`).
  `--preload librocprofiler-sdk.so` solves the wheel's second SDK; `--kernel-iteration-range` traces a later dispatch.
  `wavewait rank` ranks a process from its kernel trace. The walk follows multi-kernel code objects (entry from code.json) and
  MIOpen's Sp3 kernels (s_version, s_call_b64, computed s_setpc_b64). `att-capture.sh` forwards ATT_* through gpu-wait.
  `tools/torch-e2e.sh` passed on torch 2.13.0+rocm7.2. Open: 9 of 44 torch dispatches differ from AMD on
  `s_waitcnt` rows after `ds_store_b128` (2.4 cycles per hit on the matmul, issues and hits exact).
- 2026-10-30 (TRELLIS.2): one mesh traced end to end (`tools/comfy-trace.sh`, `tools/comfy_join.py`, `wavewait rank --stages`, busy as a union).
  120.5 s bare, GPU busy 51.4 s, samplers 33 %, mesh post-processing 53 %. A GPU reset came during the server preflight, cause not proven.
- 2026-11-02: a walk with mismatches now exits 3 (table, diff, budget, app); `--allow-mism` shows it. A desync once gave a false "issue wait" on mojo-baro.
- 2026-11-02: a dispatch whose code.json has rows but no code object id now gets the object holding those rows with an aligned walk, not the next free one. Several fits print `(1ofN)`. Mojo-baro att-z1 dispatch 225: rmsnorm 96493 cycles became gemv_kq 1105904; audit 72 of 72 on 32 runs.
- 2026-11-02: forked parallel walk dropped: 5.27 s vs 5.25 s serial on att-z1, one mega dispatch of 33 MB holds 4 s of the 5.3 s. Speed work belongs inside the walk. `check.sh` must run under pixi: bare `mojo` here is a 1.3 nightly.
- 2026-11-02: `tools/torch-e2e.sh` passed on torch 2.13.0+rocm7.2. The matmul's `s_waitcnt` gap is a split of cycles between a `ds_store` and what follows; totals stay within 0.12 %. AMD gives `ds_store_b128` 5 cycles and `ds_store_b32` about 1 more than wavewait. Holding one cycle per data dword moved the wait only from 15952 to 14586 of AMD's 9659, and it was dropped. Known limit.
- 2026-11-07: capture is rocprofv3 ATT only. `tools/run_hsaco` (Mojo, HIP runtime) launches a code object under `tools/att-capture.sh`;
  the one-workgroup KFD path, its patch and the pickle input are gone. The 14 probes are assembly (`probes/*.s`) checked against
  `probes/golden/` in `check.sh`. `tools/from-att.sh` builds the pc map with `tools/pcmap.awk`. UNVERIFIED on the GPU: `run_hsaco`
  and the probes were built and checked on the CPU only; the first run is `tools/att-capture.sh .work/att/bank -- tools/run_hsaco
  build/probes/bank.hsaco bank 192 32 128` (waves of several workgroups may share CU 3 and perturb a single-wave probe).
  [Closed on 2026-11-29 for `run_hsaco` and 13 of the 14 probes; `hunt_nop_sleep`: see the entries of that date.]
- 2026-11-12: a kernel that calls a non-inlined device function walks (baro-miner quantus_search -> permute, 221 KB): the code.json label row is found wherever it sits, `s_swappc_b64` is a jump to the pc its sgpr pair holds, lost walks show their mismatches. `--causes` prints `cycles by function`. Full capture: 802869089 cycles, 35007120 issues = AMD - 1 per wave. Fixture `fixtures/app_call` (1 wave, cut by `tools/att-trim.sh`). Rules: `docs/rules.md`.
- 2026-11-29 (live GPU, `tools/check-live-gpu.sh`, gfx1100, ROCm 7.2.4): `run_hsaco` and the probes ran on the GPU for the first time since they were
  rewritten. Steps: `saxpy` PASS (`PASS saxpy: 28 rows, mism 0, oracle ok`; 8 waves on CU 3, AMD's per-wave and per-pc checks agree),
  `empty` PASS (a grid-1 `run_hsaco` of a hipcc code object traces nothing: `wavewait app` lists saxpy and the fill kernel at 0 waves, and
  `att-capture.sh` now ends in `FAIL att: 2 dispatches, 0 with a wave on CU 3`; before it printed `att: 2 traces ... (0%)` and exited 0),
  `warm` PASS on three runs (`warm: saxpy iteration 1000 of 2000`, the traced dispatch is the 1000th saxpy of the kernel trace; cold 46435 and
  35327 cycles against warm 38910 and 34892). `probes`, per probe (every probe launched by the line in its own header, 192 workgroups, CU 3):
  `PASS probe bank: waves 1`, `barrier: waves 4`, `gap_bank: 1`, `gap_exec0: 1`, `gap_loop: 1`, `gap_trans: 1`, `gap_wmma: 1` (2 on another run),
  `hunt_ds_wide: 1`, `hunt_salu_valu: 1`, `icache_gemmlike: 1`, `icache: 1`, `lds_depth: 4`, `lds_mix: 4`, all mism 0, and
  `FAIL probe hunt_nop_sleep`: in three captures AMD's decoder has the wave (SE0 CU3 SIMD3, 6 instructions) and `wavewait app` lists the
  kernel at 0 waves (`wavewait app RUN --dispatch 2`: `FAIL trace: no instruction packets for the traced SIMD`, src/trace.mojo:641). A walk
  defect of src/, not fixed here; capture `.work/live-gpu/probe-hunt_nop_sleep` (copy in `.work/p3/hunt_nop_sleep-capture`). So `run_hsaco`
  and 13 of 14 probes are verified; `hunt_nop_sleep` stays UNVERIFIED. `gap_exec0` once had no wave on CU 3 in a capture and landed
  in the next three: `check-live-gpu.sh` captures a probe up to 3 times when CU 3 got none. Under `rocprofv3 --kernel-trace` a
  192 x 256 spin kernel of 1 s took 5 to 10 s (its workgroups did not all become resident); `examples/saxpy_loop.hip` uses 48 x 128.
- 2026-11-29 (v1.3.0 merge): causes are decided per issue (`checks/causes.sh`: an awk oracle over `WAVEWAIT_PACKETS=all`);
  the walk reads flat per-pc lists (32 MB `.att` through `app`: 1.54 s -> 0.95 s, 68.2 -> 71.6 MB, best of 5); branch
  executions are counted (op 4). The CLI has one strict parser, `FAIL args` / `FAIL input` with exit 1 and `--json` for
  every output (`checks/cli.sh`). `hunt_nop_sleep` walked 0 waves because pass 1 kept a blob only after an INST packet;
  fixed, and its GPU capture is `fixtures/app_nop` (5 rows equal to AMD's stats csv). A fresh live `probes` run on the
  merged tree is PENDING (queued behind a 24 GB GPU job). Phones at merge time: only the Flip4 on wireless (resolve-only:
  psn R5CTB2LHPDE, the USB lock); oneplus and samsung PENDING.

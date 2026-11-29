# wavewait phone devices

Measured 2026-11-20 to 2026-11-24. No root on any phone. flip (SM-F721B, Adreno 730) reads no counter either; its kernels are raced by GPU event time (section Adreno 730 below).

| device | GPU | Android | KGSL counters (ww-phone) | Perfetto gpu.counters (ww-perfetto) |
|---|---|---|---|---|
| oneplus HD1913 | Adreno 640, a6xx | 12 | work: 873 countables, 10 passes | work: 23 metrics at 100 us |
| xiaomi 25128PNA1C | Adreno 840, a8xx (SM8850) | 17 | READ = EPERM (driver flag perfcounter=0) | producer runs, values are placeholders |
| flip SM-F721B | Adreno 730, a7xx | 16 | READ = EPERM on all 1355 reserved countables | producer runs, reports the display (GPU util 2.6 % during the kernel) |
| samsung SM-A217F | Mali Bifrost (Exynos 850), 1 core | 12 | n/a: Mali; `tools/wwm.cpp` (Arm libGPUCounters, /dev/mali0) reads 240 counters, no root | n/a (no producer) |

Mali probes (samsung): alu -> alu 91 %; stream -> wait 74 % (instruction issue starvation = memory latency);
efu -> alu 98 % (Bifrost runs exp/rsqrt on the arithmetic unit); branch -> alu 54 % + **branch 43 %** (Warp divergence
80 %: Mali shows divergence, Adreno does not). Q4 GEMV on Mali, best of 3, checksums identical to oneplus:
naive 123.2 ms, work-group 19.7 ms, uchar4/float8 14.8 ms (8.3x), still top cause wait (memory latency).

`gemv_q4_v6.cl` (uchar16 per lane, one scale per load) splits by GPU, checksums identical:

| | v4 | v6 | why (wavewait counters) |
|---|---|---|---|
| oneplus Adreno 640 | 1.73 ms | **1.43 ms (-17 %)** | fewer, larger loads |
| samsung Mali Bifrost | **14.0 ms** | 17.8 ms (+27 %) | v6: 100 % of warps use all registers (> 32), occupancy halves, issue starvation +53 %, same bytes read |

Pick per GPU: v6 on Adreno, v4 on Mali. `examples/phone/gemv_best.cl` (-> v4) and `gemv_best.adreno.cl` (-> v6):
`ww-phone` uses `K.adreno.cl` / `K.mali.cl` when present (checked: oneplus ran v6, samsung v4, same checksum). On Mali check `All registers warp percentage` before widening vectors.

Probe kernels on oneplus (`examples/phone`):

| probe | top cause (ww-phone) | SP_ALU_WORKING / us | WAVE_LONG_SYNC / us | Bus Busy % (Perfetto) | ALU instr/s (Perfetto) |
|---|---|---|---|---|---|
| alu.cl (64 dependent mads) | alu 64 % | 1595 | 39 | 8.1 | 144 G |
| stream.cl (1 read, 1 write) | mem 43 % | 136 | 299 | 54 | 23 G |

- xiaomi: turning the flag on (`/sys/class/kgsl/kgsl-3d0/perfcounter`, root:shell rw) power-cycles the GPU and
  rebooted the phone. Never write it by hand. With the flag at 0 neither path has data.
- OpenCL `fma()` on Adreno 640 is emulated: 352 ms vs 1.95 ms for `mad()`.
- Wireless debugging turns off on every reboot: the serial is found at run time by `scripts/ww-adb`. `DEV` is a nickname
  or any adb serial, `ro.serialno` or model string; only entries in state `device` count (an `offline` or `unauthorized`
  one ends in `FAIL adb:` naming the state), entries of one phone are merged by `ro.serialno`, USB before wireless.
- xiaomi also has no `VK_KHR_performance_query` (`tools/wwv.c`): three routes closed without root.

## Cause map validation (oneplus, 2026-11-20)

| probe | expected | got | verdict |
|---|---|---|---|
| alu.cl | alu | alu 64 % | ok |
| stream.cl | mem | mem 43 % | ok |
| efu.cl (native_exp/rsqrt chain) | efu | efu (top) | ok |
| branch.cl (divergent 8-mad paths) | branch | alu 71 %, branch 6 % | divergence costs ALU on Adreno: both paths run; branch bucket = join/ctrl overhead only |
| fetch.cl (512 straight-line mads, 564 instr) | fetch | alu 76 %, fetch 0 % | 4.5 KB fits the I-cache; 2048 lines ran the compiler out of memory: fetch unvalidated |

## Q4 GEMV optimized with wavewait (4096 x 4096, 8 MB weights; identical checksums for all versions)

| version | change | us/run (best of 5) | what wavewait said |
|---|---|---|---|
| gemv_q4.cl | one thread per row | ~24000 | alu 39 %, idle 31 %, mem 25 % |
| gemv_q4_wg.cl | 64-lane group per row, adjacent bytes, local reduce | 2621 | idle 31 -> 6 %, now alu 70 % |
| gemv_q4_v4.cl | uchar4 + float8 per lane | 1749-1815 | SP busy cycles -34 % (the window time said +6 %: clock noise) |
| (v5, deleted) | float8 accumulator from an ablation hint | 1781 | no gain: the hint was a dead-code delta |

Per-line ablation of v4: `examples/phone/gemv_q4_v4.ablate.txt`; listing: `gemv_q4_v4.listing.s` (133 instructions).
- Live re-record vs fixtures (`scripts/check-live-phone.sh`, 2026-11-20): cause shares hold (alu 64 -> 62 %), kernel
  window drifts +10 % (alu) and -34 % (stream): GPU clocks are not fixed, so a `us` rule in phone-budget needs a wide margin.

- `scripts/check-live-phone.sh oneplus|samsung` (2026-11-20, both pass): per-device causes, Mali branch share >= 30 % (got 43 %),
  gemv_best per-GPU pick checksum -4153.16. Samsung: stream busy cycles -11 % vs fixture, gemv_best top cause flips between
  ls and wait run to run (close shares): neither is asserted.

## Same kernel on all four phones (gemv_best, 4096 x 4096 Q4, best of 3, checksum -4153.16 everywhere)

| phone | GPU | kernel | us/run | ~GB/s of weights |
|---|---|---|---|---|
| xiaomi | Adreno 840 | v6 | 452 | 18.6 |
| flip | Adreno 730 | v6 | 774 | 10.8 |
| oneplus | Adreno 640 | v6 | 1426 | 5.9 |
| samsung | Mali-G52, 1 core | v4 | 14000 | 0.6 |

xiaomi and flip: `check-live-phone.sh xiaomi|flip` runs result + time only (counters closed without root).

## Q4_0 GEMV 4096 x 14336 (llama.cpp flat layout) vs llama.cpp kernel_mul_mat_q4_0_f32_8x_flat, best of 3, us/run

Same build flags as llama.cpp (-cl-std=CL3.0 + fast math), checksum 83640.1 for every kernel on every phone.

| phone | q4_0_ours (1 row/group) | q4_0_ours_r4 (4 rows, x shared) | llama 8x_flat |
|---|---|---|---|
| xiaomi Adreno 840 | 1497 | **743** | 736 |
| flip Adreno 730 | **2703** | 5546 | 12645 |
| oneplus Adreno 640 | **5058** | 20603 | 71037 |

oneplus wavewait: llama 1805 instructions, mem 73 %; ours 201 instructions, alu 83 %. Folding the -8 out or a
magic-number nibble->float (v2, v3) changed nothing (compiler already did it; deleted). `q4_0_best.cl` -> ours,
`q4_0_best.a8xx.cl` -> r4 (ww-phone picks K.GEN.cl, then K.VENDOR.cl). Not yet raced: llama.cpp gemv_noshuffle
(its real Adreno path for >= 512 dims: transposed weights as image buffers, which wwk cannot pass yet).

OpenCL event timing (`gpu_us` in run.txt, `wwk` since 2026-11-20): GPU START->END per kernel, no counters needed. Host time
overstates by 4-18 %. xiaomi GPU us: ours_r4 624, llama 8x_flat 595 (llama ~5 % ahead, not a tie); flip: ours 2521, llama 12313.

## Q4_0 GEMV at Qwen3-8B decode shapes vs llama.cpp gemv_noshuffle (xiaomi Adreno 840, 2026-11-20)

`wwk` takes `img:MB:r32ui|rgba32ui|rgba32f|rgba16f` (an image1d_buffer over a buffer) and 2D `g=X,Y l=X,Y`, so
llama.cpp's real Adreno decode kernel runs as it does in ggml-opencl (`-DSIMDGROUP_WIDTH=64`, with and without
`-DVECTOR_SUB_GROUP_BROADCAST`, global (M/2, 4), local (64, 4)). Driver: `scripts/ww-phone-race` (wwk with an empty
counter list: `ww-phone xiaomi` stalls on the full list). us per kernel, best of 2 rounds, fixed fill (timing only).

| M x K | ours_r4 | **ours_s8** | noshuffle | noshuffle + vec broadcast |
|---|---|---|---|---|
| 4096 x 4096 | 168.5 | 155.1 | **152.6** | 153.1 |
| 1024 x 4096 | 46.8 | **45.8** | 70.7 | 63.2 |
| 12288 x 4096 | 486.2 | **443.9** | 524.7 | 484.7 |
| 4096 x 12288 | 483.6 | 457.0 | **453.9** | 457.5 |
| 151936 x 4096 | 6855 | **5928** | 9632 | 8423 |

Read ceiling, same harness: any read pattern (row walk, image texels, grid-stride with 4 loads in flight) streams
65.5 GB/s (8 MB in 128 us); q + scales of 4096 x 4096 cannot go under ~144 us, so noshuffle is at ~95 % there and
a 10 % kernel win exists only where it under-fills the GPU (1024 rows, the 151936-row output). ours_s8 =
`ours_r4` with 8 rows per 64-lane group and `sub_group_reduce_add` instead of the local-memory tree (6 barriers);
16 rows, 2 rows, and two adjacent blocks per lane (32 B loads) were all slower. Summed over a Qwen3-8B token:
ours_s8 ~69 ms vs noshuffle's best per shape ~75 ms.

## Adreno 640: GEMV and stream re-tuned by load count (oneplus only, 2026-11-24)

`ww-phone` said alu 87 % on `gemv_q4_v6.cl` and 82 % on `q4_0_ours.cl`, yet neither was bound by arithmetic: with
the x loads replaced by a constant the one-row kernel ran 2.3x faster (1350 -> 589 us). One lane step loaded 16 bytes
of weights and 128 bytes of x (8 `ldg`). On Adreno 640 issuing cached loads is charged to the alu bucket, so the
counters could name the bucket but not the lever; a load ablation and the `ldg` count in the listing did.

Times are the best of 3 interleaved rounds of one race with every arm in it (`scripts/ww-phone-race`, OpenCL event
time; the two -DU8 rows of Q4_0 come from an earlier 4-round race), cycles are SP busy cycles from `ww-phone`
(clock-free). Every arm of a kernel writes the same bytes (FNV-1a of y, `hash` beside the checksum: GEMV fcd74d2c,
Q4_0 5e2f1136, stream 39555985).

| kernel | change | us/run | busy cycles | cause shares (alu / mem / idle) |
|---|---|---|---|---|
| gemv_q4_v6.cl (4096 x 4096) | baseline | 1302 | 34.4 M per 20 runs | 87 / 5 / 0 |
| gemv_q4_v9.cl -DU8 | 4 rows per group share the x loads, scalar accumulators, one barrier | 892 (-32 %) | 23.5 M (-31 %) | 85 / 6 / 0 |
| **gemv_q4_v9.cl** | + nibbles from 32-bit words (one `shrm` each) | **655 (-50 %)** | 16.8 M (-51 %) | 81 / 9 / 0 |
| q4_0_ours.cl (14336 x 4096) | baseline | 4715 | 43.3 M per 8 runs | 82 / 8 / 0 |
| q4_0_ours_x4.cl -DU8 | 4 rows per group share the x loads | 3247 (-31 %) | | |
| **q4_0_ours_x4.cl** | + nibbles from 32-bit words | **2271 (-52 %)** | 24.2 M (-44 %) | 83 / 7 / 0 |
| stream.cl (4 MB) | baseline, one float per thread | 358 | 2.16 M per 5 runs | 33 / 33 / 22 |
| **stream_v2.cl** | float4 per thread (W = 8, 16: same) | **272 (-24 %)** | 1.97 M (-8 %) | 7 / 87 / 0 |

Where v9's 661 us go (same race, loads replaced by constants one stream at a time): no x loads 595, no scale loads
624, neither 506, no weight loads either 228. The 8 MB of weights cost ~280 us (~29 GB/s; `stream_v2` moves 8 MB
in 265 us, 30 GB/s), the arithmetic ~230 us, and the two do not overlap.

Tried and rejected on this GPU (us/run against the reference in the same race):

| lever | result | reading |
|---|---|---|
| nibbles from words on the one-row kernel | 1343 vs 1302 | no gain while the x loads bound it; -27 % once they were shared |
| one barrier instead of the 7-barrier local tree | 1340 vs 1343 | barriers are not the cost |
| `sub_group_reduce_add` (cl_khr_subgroups, needs `-cl-std=CL2.0`) | 1756 vs 1381 | slower than local memory here |
| R rows as a row loop, x reloaded per row, R = 4 / 8 / 16 / 32 / 64 | 1420 / 1367 / 1623 / 2762 / 4465 vs 1381 | no gain without sharing; local memory of R * 256 bytes per group cuts the groups in flight |
| 8 rows unrolled (2 KB local) | 1043 vs 655 | code size 1379 instructions |
| reduce row by row in 256 bytes of local memory, R = 4 / 8 / 16 | 791 / 1190 / 3323 vs 665 | 2 barriers per row cost 19 % at R = 4 |
| fold the -8 into one term per block | 835 vs 661 | 16 more live registers |
| all weight and scale loads issued before the math | 916 vs 661 | live registers again |
| half-precision products (and block sum) | 855 (675) vs 661 | no fp16 gain; the fixed fill cannot show its rounding |
| 32-bit offsets, `-cl-mad-enable`, `-cl-fast-relaxed-math` | 681, 667, 676 vs 661 | nothing |
| weights as an rgba32ui image1d_buffer, one texel per block | 825 vs 655 | the image path loses; mem was never the top cause |

`q4_0_ours_r4.cl` (the Adreno 840 pick) is 4x slower than the baseline here because its `float acc[R]` goes to
private memory; `q4_0_ours_x4.cl` is the same idea with four scalars. Picks: `gemv_best.a6xx.cl` -> v9,
`q4_0_best.a6xx.cl` -> x4. The picks differ in global size and local bytes, so pass `-- auto` to `ww-phone` (the
kernel's own `// wwk args:` line); v6's global size would run v9 past the buffers.

Energy and 60 s sustained (`scripts/ww-phone-sustain`; rows with the USB input pinned: charger mV equal in the
idle and the run window, idle power at the port limit):

| kernel | runs/s over 60 s (first -> last 10 s) | W above idle | mJ/run |
|---|---|---|---|
| gemv_q4_v6 | 705 (708 -> 703) | 2.23 | 3.16 |
| gemv_q4_v9 | 1217 (1219 -> 1209) | 2.31 | **1.90 (-40 %)** |
| gemv_q4_v9, `hint=normal` | 1242 | 2.36 | 1.90 |
| gemv_q4_v9, `hint=low` | 509 | 0.56 | 1.11 |
| q4_0_ours | 189 (190 -> 189) | 1.90 | 10.07 |
| q4_0_ours_x4 | 337 (348 -> 323) | 2.28 | **6.76 (-33 %)** |
| stream / stream_v2 | 2281 / 2657 | 2.06 (corrected idle) / 2.21 | 0.90 / 0.83: inside the noise |

The phone draws about the same 2 W above idle whatever the kernel, so energy per run follows time. No throttling in
60 s. `cl_qcom_perf_hint` normal equals the default; low trades 2.4x the time for -42 % energy per run. The battery
current comes in 78 mA steps and repeats differ by 0.2 to 0.35 W: differences under ~10 % are not resolved.

Device strings (`wwk ... info`): OpenCL 2.0, driver E031.37.12.05; has cl_khr_subgroups, cl_khr_fp16,
cl_qcom_perf_hint, cl_qcom_subgroup_shuffle; no cl_qcom_reqd_sub_group_size, no integer dot product.

## Adreno 730 (Flip4): GEMV 2.6x and 2.9x, picks for a7xx (2026-11-24, two sessions on one phone)

Counters are closed on this phone (READ = EPERM), so there is no cause table: the evidence is time, output hash, a
load ablation and battery energy. Driver: OpenCL 3.0, compiler E031.38.11.14, with `cl_khr_subgroups`,
`cl_qcom_reqd_sub_group_size`, `cl_qcom_dot_product8`, `cl_qcom_recordable_queues`; no `cl_khr_integer_dot_product`.

The clock comes first. The GPU runs at five clock levels spanning 2.05x (pure-ALU reference 67 to 138 us). Slow
levels were seen with the scrcpy mirror on, and then a best-of race compares one arm's fast run with another's slow
run; with the mirror off every kernel held the fast level for 40 s while the GPU zone rose to 66 to 74 C.
`COOL=38000 scripts/ww-phone-race flip ...` starts every run at or under 38 C (a rule that worked in 69 of 69 runs,
not a measured threshold) and carries a reference arm; the table is from that race (two rounds, values within 1 %).

| kernel | arm | us/run | vs baseline | mJ/run (40 s, on battery) | note |
|---|---|---|---|---|---|
| GEMV Q4 4096 x 4096 | gemv_q4_v6.cl | 728 | | 2.98 | pick before |
| | **gemv_q4_v9.cl** | **281** | **-61 %** | **1.87** | pick `gemv_best.a7xx.cl`; same bytes |
| | gemv_a730_sg.cl -DR=4 | 279 | -62 % | 1.88 | subgroup reduce: a tie |
| | gemv_a730_sg.cl -DD8 | 239 | -67 % | 1.42 | int8 x: output changes on real activations |
| Q4_0 14336 x 4096 | q4_0_ours.cl | 2510 | | 9.85 | pick before |
| | q4_0_ours_x4.cl | 920 | -63 % | 6.13 | same bytes |
| | **q4_0_a730_sg.cl** (8 rows) | **860** | **-66 %** | **5.64** | pick `q4_0_best.a7xx.cl`; same bytes |
| | q4_0_a730_d8.cl | 710 | -72 % | 4.84 | int8 x |
| | llama.cpp gemv_noshuffle | 740 | -71 % | | other weight layout |
| stream 32 MB / 4 MB | stream.cl -> stream_v2.cl | 1752 -> 1650 / 222 -> 190 | -6 % / -15 % | | same bytes; the bus (38.8 GB/s) |

- Sharing the x loads over 4 rows is the large lever here (-59 % on both kernels, -32 % on the Adreno 640); nibbles
  from 32-bit words add -5 % and -10 % (-27 % on the 640). Load ablation of v9: 285 us = arithmetic 67 + weights 107
  + x loads 65 + scale loads 39.
- The subgroup reduce gains nothing at 4 rows (the one barrier was not a cost). At 8 rows it wins on Q4_0 (-6 %) and
  loses on the gemv_q4 layout (479 us). `sub_group_reduce_add` placed after a lane-dependent branch returns wrong
  sums on this driver: all reduces come before the first `if (l == i)`.
- `qcom_dot8_acc` (signed x unsigned bytes, saturating, `-cl-std=CL3.0`) gives the fastest and lowest-energy arms,
  and they lose least at the slow clock (710 -> 1093 us against x4 920 -> 1724). They need int8 activations.
- `float acc[R]` goes to private memory on this compiler too: the Adreno 840 kernels (r4, s8) run 2 to 2.6x slower
  than the baseline here.
- Energy: phone on battery, mirror stopped, live battery current through `service call batteryproperties 1 i32 2`
  (`dumpsys battery` `current now:` refreshes every 30 s and is not a sampler; the PMIC ibat zones do not read).
  One 40 s sample per arm. The fast kernels draw more power (3.6 -> 5.2 W over idle) and less energy per run.
- `scripts/check-live-phone.sh flip` runs the a7xx pick with the kernel's own args (checksum -4153.16, 283 us).

## Fire TV Stick 4K (2nd gen): not ported, no counter path (measured 2026-11-23)

The stick's GPU is not Mali: SurfaceFlinger reports `Imagination Technologies, PowerVR Rogue GE9215` (board mt8696,
Fire OS 8.1, Android 11, no root, adb as `shell`). wavewait has a Mali route (`tools/wwm.cpp`, libGPUCounters through
`/dev/mali0`) and an Adreno route (KGSL, Perfetto), and neither has a counterpart here:

| route | result on the stick |
|---|---|
| Mali libGPUCounters | `/dev/mali0` does not exist; the kernel module is `pvrsrvkm_matisse` (PowerVR) |
| KGSL | Qualcomm only; not present |
| Perfetto `gpu.counters` | `perfetto --query` lists producers traced, traced_probes and surfaceflinger only; a trace that asks for `gpu.counters` and `gpu.renderstages` for 1 s writes 578 bytes, no GPU data |
| PowerVR HWPerf | the debugfs node `/sys/kernel/debug/pvr` is absent for the shell user, and the counters need a privileged client |

A port would be a new vendor backend with no readable counter source, so it is not S size. Decision: do not port;
the stick's CPU side is covered by `corewait` (simpleperf, Cortex-A55 events) and its memory by `heaptide android`.
`libOpenCL.so` exists in `/vendor/lib`, so an OpenCL kernel could be timed with events (the `wwk` path), but that gives
a duration, not stall causes, and is not wavewait's report. Reopen if a PowerVR-capable counter route appears without root.

## Resolver and lock, live (2026-11-29)

`scripts/ww-adb` on the phones attached that day, one phone at a time under its lock (the CPU side is `checks/capture.sh`):

| call | result |
|---|---|
| `check-live-phone.sh oneplus` | `ok live: oneplus`: alu top alu, stream top mem, efu top efu, branch and fetch top alu (not asserted); busy cycles against the fixtures 4033513 -> 4032464, 2401037 -> 2399380, 5694320 -> 5692535 (0 %); gemv_best checksum -4153.16 |
| `check-live-phone.sh ce56368f` (the serial) | `ok live: ce56368f`: the same top causes; 4033513 -> 4033427, 2401037 -> 2404022, 5694320 -> 5695700 (0 %); checksum -4153.16 |
| `LOCK_WAIT=60 check-live-phone.sh xiaomi` | run-only, `ok live: xiaomi (run-only)`: two wireless entries (`192.168.178.47:37805`, `adb-6d344501-0IVHWk._adb-tls-connect._tcp`) resolve to one phone, psn 6d344501, lock `phone-6d344501.lock`; gemv_best.adreno.cl checksum -4153.16, best 443 us/run after 1 s of warm-up |
| `WW_RESOLVE_ONLY=1 ww-phone flip ...` | serial `R5CTB2LHPDE` (USB; the wireless `192.168.178.63:43633` is attached too), psn R5CTB2LHPDE, gen a7xx, lock `phone-R5CTB2LHPDE.lock`; getprop only, no kernel (the tester lane uses this phone) |
| `check-live-phone.sh samsung` | `PENDING`: SM-A217F is not attached, so Mali stays unverified |
| `ww-phone 0123456789ABCDEF ...` | `FAIL device: 0123456789ABCDEF has no Adreno or Mali counter path`, exit 1 |

The A70 (model A70, MT6580, Android 5.1, USB serial 0123456789ABCDEF): `getprop ro.board.platform` = `mt6580`, `ro.build.version.release` = `5.1`,
`ls /dev/kgsl-3d0 /dev/mali0` = `No such file or directory` twice. No Adreno and no Mali: no counter path, not ported.
`timeout 10 adb -s ce56368f shell pidof wwk` printed nothing after the runs. Before this, `~/.cache/corewait` held 13 `phone-*.lock`
files for 5 phones (one per script key and transport).

## Safety rules

Each cost a reboot or a hung phone. Every phone script follows them.

- Never write `/sys/class/kgsl/*` knobs from a tool (`perfcounter`=1 power-cycles the GPU on some phones).
- Never reserve the CP, RBBM, ALWAYSON or PWR counter groups around a kernel; keep a counter window under 100 ms on Adreno.
  Mali only reads counter dumps (`WWK_LONG=1` is safe on `wwm`, never on `wwk`).
- Every adb call runs under host `timeout`; output goes to a file on the device and is pulled after. A frozen phone hangs
  `adb shell` for minutes otherwise.
- The first run of a new probe goes on one phone only.
- Valid countables come from Mesa's `aNxx_perfcntrs.xml` (`assets/adreno/`), not from KGSL QUERY (it lists countables in use).
- KGSL READ takes at most 100 counters per call (more is EINVAL).
- One run per phone at a time: the scripts hold `~/.cache/corewait/phone-<ro.serialno>.lock` (one per phone, whichever
  transport: `scripts/ww-adb` `ww_lock`; `WW_LOCK_DIR` moves the dir for tests) and, so that a script that still locks by adb
  serial excludes too, the old `phone-<adb serial>.lock` of every transport of that phone, `LOCK_ID` and `FLIP_SERIAL`. Every adb
  call closes the lock fds (`ww_adb`) so a restarted adb server cannot keep them.
- A phone outside the four nicknames needs a counter path: `/dev/kgsl-3d0` (Adreno 6xx to 8xx) or `/dev/mali0`. The resolver
  reads it with `test -e` and `getprop`; with neither node the run ends in `FAIL device: SERIAL has no Adreno or Mali counter path`
  before anything is pushed. `WW_RESOLVE_ONLY=1` prints serial, psn, gen and lock and stops there (the only call on a phone
  another lane uses, such as the Flip4).
- Timing runs are at least 4 s of back-to-back batches with the first second dropped; a race carries a pure-ALU reference
  arm, because phone GPU clocks have several levels. Compare variants only inside one race.
- Battery watts are a lower bound on a USB-charged phone; an energy run needs `dumpsys battery` `status: 3` (cable out).

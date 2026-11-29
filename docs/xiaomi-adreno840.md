# xiaomi 25128PNA1C (Adreno 840): judging a kernel without counters

Measured 2026-11-24, no root. Device table and earlier races: `DEVICES.md`. Driver `OpenCL 3.0 QUALCOMM build:
0842.44.1 Compiler E031.50.19.29`.

No shader counter is readable on this phone, so a kernel change is judged by three numbers:

```
scripts/ww-phone-ab OUT ARMS 5        # GPU event time, warm, best of 5, checksum per arm
scripts/ww-phone-ab OUT ARMS 0 60     # 60 s sustained: runs/s first and last 10 s, battery W over idle, GPU C
```

`ARMS` holds one arm per line: `NAME K.cl N WWS_ARGS...` (`tools/wws.c` takes wwk's kernel args plus
`hint=high|normal|low`, `duty=`, `dump=`).

## Energy only counts with the cable out

| route | result |
|---|---|
| `/sys/class/power_supply/battery/*` | Permission denied for shell |
| power monitor rails (`dumpsys powerstats` lists a `gpu` channel; `tools/wwe.java`) | 0 uWs on every rail, idle and under load |
| PMIC zones `pmih010x-ibat-lvl0` (mA, + = discharge) x `vbat` (mV), phone on USB | the charger hides the load: the stream kernel reads 0.65 W |
| same zones, `dumpsys battery` status 3 (cable out, wireless adb) | idle 0.14 W, stream kernel 1.42 W over idle |

mJ per enqueue = W over idle / enqueues per s. It is the whole phone's extra draw. Two runs of one kernel differed
by 1 to 5 %.

## Q4_0 GEMV levers (4096 x 4096 unless noted; identical checksums)

| kernel | us | mJ/op (25 s / 60 s) | C after 60 s |
|---|---|---|---|
| `q4_0_ours_r4.cl` (local tree, 6 barriers) | 160.8 | 0.371 / 0.400 | 79.5 |
| `q4_0_ours_s8.cl` (subgroup reduce, 8 rows per wave) | 144.7 | 0.362 / 0.385 | 85.3 |
| `q4_0_ours_d8.cl` (block dot as `dot_4x8packed_us_int`) | 144.4 | 0.310 / 0.335 | 70.5 |
| llama.cpp `gemv_noshuffle` (image weights) | 139.2 | 0.326 / 0.384 | 86.4 |

- s8 is 8 to 11 % faster than r4 at 1024, 4096 and 151936 rows; noshuffle wins only at 4096 x 4096 (72.0 against
  40.0 us at 1024 rows, 8557 against 5115 us at 151936 rows).
- d8 costs the same time as s8 and 13 to 14 % less energy (16 % less than r4). It quantizes x to int8, so its output changes on real
  activations: exact only where `x * XS` is an integer (the harness fill).
- No gain: fp16 products (`-DH16`), local size 1024 (`-DNSG`, 8 % slower), `-cl-fast-relaxed-math`.
- `qcom_reqd_sub_group_size("full")` with local 128 halves the checksum: the reduce still covers 64 lanes.
- `qcom_dot8_acc`: the probe (near-constant arguments) passes the frontend with `-cl-std=CL3.0` and fails the build
  with CL -6. That is the probe, not the builtin: on the Adreno 730 the same probe fails and a real kernel builds
  and runs (`q4_0_a730_d8.cl`). Not yet tried in a real kernel on the 840. The Khronos packed dots match their spec
  (`examples/phone/dot8_probe.cl`: -255, 1, 65025, 102).
- Perf hint: normal equals the default; low costs 5x the time and saves 40 % energy per GEMV (d8: 0.187 mJ).
- No kernel throttled within 60 s.

## Stream kernel

`stream.cl` moves 68 GB/s (32 MB read and written in 941 us), the read ceiling of this phone. Wider loads
(`stream_v.cl`, 4 or 16 floats per thread) and local 1024 are within 2 % or slower. It has two speed states,
941 and 1125 us at the same 1.41 W, and we do not know what switches them: compare stream arms only inside one
interleaved set.

## Rules that came out of this

- A timing run right after the build sees idle GPU clocks (s8 173 us, 143 us after 1 s): `ww-phone-ab` drops the
  first second.
- The wireless serial is `adb-6d344501-...._adb-tls-connect._tcp`; it vanishes for a moment when the cable goes
  back in, and a run in flight dies with it. The scripts no longer depend on it: `scripts/ww-adb` merges the wireless
  entries (and the USB one) by `ro.serialno` (here `6d344501`) and holds one lock, `phone-6d344501.lock`; `DEV` may be
  `xiaomi`, that `ro.serialno` or any of the adb serials.

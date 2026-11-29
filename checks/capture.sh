#!/usr/bin/env bash
# checks/capture.sh: the capture verdict, tools/att-warm.sh and the phone resolver and lock, all without a GPU or a phone.
#   WW=build/wavewait  SCRIPTS=scripts  TOOLS=tools  (point SCRIPTS and TOOLS at another tree to run this check against it)
# A stub adb (fixtures/phone-dev/bin/adb) answers `adb devices -l` and getprop from fixtures/phone-dev; fake rocprofv3
# programs copy fixtures/app (one dispatch with waves, one empty), only the empty one, or the kernel trace of fixtures/rank.
# Every failed case prints its own FAIL line; the exit status is 1 if there was one.
set -euo pipefail
cd "$(dirname "$0")/.."
WW=${WW:-build/wavewait}; SCRIPTS=${SCRIPTS:-scripts}; TOOLS=${TOOLS:-tools}
root=$PWD; T=.work/capture-check; rm -rf "$T"; mkdir -p "$T/home" "$T/locks" "$T/dec"
bad=0
no() { echo "FAIL $1: $2"; bad=1; }
has() { [[ $out == *"$1"* ]]; }   # no pipe into grep -q: a hit would SIGPIPE the writer under pipefail
stub=$root/fixtures/phone-dev/bin; fx=$root/fixtures/phone-dev
: > "$T/adb.log"; printf 'a\tk.cl\t1\t\n' > "$T/arms.tsv"

#@section verdict
# ---- att-capture.sh verdict: fake rocprofv3 programs
printf '#!/bin/sh\necho "$*" >> %s/rocargs\nwhile [ $# -gt 0 ]; do [ "$1" = -d ] && d=$2; shift; done\nmkdir -p $d; cp -r %s/fixtures/app/. $d/\n' "$root/$T" "$root" > "$T/fake-app"
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -d ] && d=$2; shift; done\nmkdir -p $d/h; a=%s/fixtures/app\ncp $a/hercule/*code_object* $a/hercule/*_0_2.att $d/h/; cp -r $a/*dispatch_2 $d/\n' "$root" > "$T/fake-fill"
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -d ] && d=$2; shift; done\nmkdir -p $d/dispatch_0; head -c 100 /dev/zero > $d/dispatch_0/1_2_shader_engine_0_2.att\ntouch $d/dispatch_0/se0_sm0_sl0_wv0.json $d/dispatch_0/code.json\n' > "$T/fake-check-sh"
chmod +x "$T/fake-app" "$T/fake-fill" "$T/fake-check-sh"; touch "$T/dec/librocprof-trace-decoder.so"
cap() {  # FAKE NAME [ENV=V...]: capture under that fake rocprofv3; out and rc
  local fake=$1 name=$2; shift 2
  rc=0; out=$(env ATT_NO_GPU_WAIT=1 ATT_ROCPROF="$root/$T/$fake" ATT_DECODER_DIR="$root/$T/dec" ATT_BUFFER=0x1000000 WAVEWAIT="$root/$WW" "$@" \
    timeout 60 "$TOOLS/att-capture.sh" "$T/cap-$name" -- true 2>&1) || rc=$?
}
cap fake-app both
[ "$rc" = 0 ] && has "att: 1 of 2 dispatches have waves on CU 3; none: __amd_rocclr_fillBufferAligned" || no verdict "fixtures/app: want 'att: 1 of 2 dispatches have waves on CU 3; none: __amd_rocclr_fillBufferAligned' and exit 0 (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
has "WARN att: dispatch" && no verdict "a partly empty capture must not WARN (the runtime's fill kernel is empty in every HIP capture): $out"
cap fake-fill fill
[ "$rc" = 1 ] && has "FAIL att: 1 dispatches, 0 with a wave on CU 3" || no verdict "fill kernel only: want 'FAIL att: 1 dispatches, 0 with a wave on CU 3' and exit 1 (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
cap fake-app cu5 ATT_CU=5
[ "$rc" = 0 ] && has "walks CU 3 only" || no verdict "ATT_CU=5: want 'WARN att: wavewait walks CU 3 only' and exit 0 (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
cap fake-fill off ATT_VERDICT=0
[ "$rc" = 0 ] && ! has "dispatches" || no verdict "ATT_VERDICT=0 must turn the verdict off (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
cap fake-check-sh shape
[ "$rc" = 0 ] && has "att: verdict skipped" || no verdict "the dispatch_0 shape of check.sh's fake: want 'att: verdict skipped' and exit 0 (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"

#@section warm
# ---- att-warm.sh: pass 1 ranks, pass 2 captures the middle iteration of the top kernel
warm() {  # NAME [ENV=V...]
  local name=$1; shift
  : > "$T/rocargs"; rc=0
  if [ ! -x "$TOOLS/att-warm.sh" ]; then out="$TOOLS/att-warm.sh does not exist"; rc=127; return; fi
  out=$(env ATT_NO_GPU_WAIT=1 ATT_ROCPROF="$root/$T/fake-warm" ATT_DECODER_DIR="$root/$T/dec" ATT_BUFFER=0x1000000 WAVEWAIT="$root/$WW" "$@" \
    timeout 60 "$TOOLS/att-warm.sh" "$T/warm-$name" -- true 2>&1) || rc=$?
}
printf '#!/bin/sh\necho "$*" >> %s/rocargs\nwhile [ $# -gt 0 ]; do case $1 in -d) d=$2;; --att) att=1;; esac; shift; done\nmkdir -p $d\nif [ -n "$att" ]; then cp -r %s/fixtures/app/. $d/; else cp "${FAKE_CSV:-%s/fixtures/rank/1_kernel_trace.csv}" $d/1_kernel_trace.csv; fi\n' "$root/$T" "$root" "$root" > "$T/fake-warm"
chmod +x "$T/fake-warm"
warm top
top=$(sed -nE '/^ *[0-9.]+%/{s/^ *[0-9.]+% +[0-9.]+ +[0-9]+ +[0-9.]+ +[0-9]+ +(.*)$/\1/p;q}' <<<"$("$WW" rank fixtures/rank --wide)")
[ "$rc" = 0 ] && has "warm: ${top:-?} iteration 3 of 5" || no warm "fixtures/rank: want 'warm: <top kernel> iteration 3 of 5' (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
a=$(grep -- '--att ' "$T/rocargs" || true)
[[ $a == *"--kernel-include-regex"* && $a == *"--kernel-iteration-range [3-3]"* ]] || no warm "pass 2 must receive --kernel-include-regex and --kernel-iteration-range [3-3]: '$a'"
# the regex must match the kernel's full name in the kernel trace (rank's text cuts long names with ...)
re=$(sed -E 's/.*--kernel-include-regex //; s/ (-d|--kernel-iteration-range) .*//' <<<"$a")
full=$(awk -F'"' '{for (i = 1; i <= NF; i++) if ($i ~ /^Cijk_Ailk/) {print $i; exit}}' fixtures/rank/1_kernel_trace.csv)
[ -n "$full" ] && [[ $full =~ $re ]] || no warm "pass 2's --kernel-include-regex '$re' does not match the full kernel name '${full:-?}'"
warm pick ATT_KERNEL=miopenSp3
[ "$rc" = 0 ] && has "warm: miopenSp3AsmConv_v30_3_1_gfx11_fp32_f2x3_stride1 iteration 3 of 5" || no warm "ATT_KERNEL=miopenSp3 must pick that kernel (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
head -2 fixtures/rank/1_kernel_trace.csv > "$T/one.csv"
warm one FAKE_CSV="$root/$T/one.csv"
a=$(grep -- '--att ' "$T/rocargs" || true)
[ "$rc" = 0 ] && has "WARN warm:" && [[ $a != *"--kernel-iteration-range"* ]] || no warm "a kernel with one dispatch must fall back to the cold capture with a WARN (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300) args '$a'"
#@section resolver
# ---- the phone resolver: one serial, one lock per phone, only entries in state `device`
phone() {  # SCRIPT ARGS...: resolve only, against the stub adb; out and rc
  rc=0; out=$(env PATH="$stub:$PATH" HOME="$root/$T/home" STUB_LOG="$root/$T/adb.log" STUB_DEVICES="${DEVS:-$fx/devices.txt}" \
    WW_LOCK_DIR="$root/$T/locks" WW_RESOLVE_ONLY="${RO-1}" WW_ADB_TRIES=1 LOCK_WAIT=1 NDK="$root/$T/no-ndk" timeout 60 "$@" 2>&1) || rc=$?
}
field() { awk -F'\t' -v k="$1" '$1 == k {print $2; exit}' <<<"$out"; }
phone "$SCRIPTS/ww-phone" flip "$T/o/flip" examples/phone/alu.cl
[ "$rc" = 0 ] && [ "$(field serial)" = R5CTB2LHPDE ] || no resolver "flip: want serial R5CTB2LHPDE (USB listed after the wireless entry), exit 0; got exit $rc: $(tr '\n' '|' <<<"$out" | cut -c1-200)"
lock_usb=$(field lock); [ "$(basename "${lock_usb:-none}")" = phone-R5CTB2LHPDE.lock ] || no resolver "flip lock is '${lock_usb:-none}', want phone-R5CTB2LHPDE.lock"
DEVS=$fx/devices-flip-wifi.txt phone "$SCRIPTS/ww-phone" flip "$T/o/flip" examples/phone/alu.cl
[ "$(field serial)" = 192.168.178.63:43633 ] && [ "$(field psn)" = R5CTB2LHPDE ] && [ "$(field lock)" = "$lock_usb" ] \
  || no resolver "flip on wireless only: want its own serial and the lock of the USB entry ($lock_usb); got '$(field serial)' '$(field lock)'"
DEVS=$fx/devices-xiaomi-wifi.txt phone "$SCRIPTS/ww-phone" xiaomi "$T/o/x" examples/phone/alu.cl
lock_x=$(field lock); [ "$(field psn)" = 6d344501 ] && [ "$(basename "${lock_x:-none}")" = phone-6d344501.lock ] || no resolver "xiaomi with two wireless entries: want psn 6d344501 and one lock phone-6d344501.lock; got '$(field psn)' '${lock_x:-none}'"
DEVS=$fx/devices-xiaomi-wifi.txt phone "$SCRIPTS/ww-phone" 6d344501 "$T/o/x" examples/phone/alu.cl
[ "$rc" = 0 ] && [ "$(field lock)" = "$lock_x" ] || no resolver "DEV = a ro.serialno whose entries have other adb serials: want the same lock as the nickname (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
DEVS=$fx/devices-oneplus-wifi.txt phone "$SCRIPTS/ww-phone" oneplus "$T/o/op" examples/phone/alu.cl
[ "$(field serial)" = adb-ce56368f-S7iQwp._adb-tls-connect._tcp ] && [ "$(basename "$(field lock)")" = phone-ce56368f.lock ] || no resolver "oneplus offline USB entry first: want the wireless entry in state device and phone-ce56368f.lock; got '$(field serial)' '$(field lock)'"
phone "$SCRIPTS/ww-phone" ce56368f "$T/o/op" examples/phone/alu.cl
[ "$rc" = 1 ] && has "FAIL adb:" && has offline || no resolver "the offline OnePlus (by serial) must end in FAIL adb: naming offline (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
for pair in "oneplus:offline" "xiaomi:unauthorized"; do
  phone "$SCRIPTS/ww-phone" "${pair%%:*}" "$T/o/s" examples/phone/alu.cl
  [ "$rc" = 1 ] && has "FAIL adb:" && has "${pair#*:}" || no resolver "${pair%%:*} must end in FAIL adb: naming ${pair#*:} (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
done
RO= phone "$SCRIPTS/ww-phone" 0123456789ABCDEF "$T/o/a70" examples/phone/alu.cl
[ "$rc" = 1 ] && has "FAIL device: 0123456789ABCDEF has no Adreno or Mali counter path" || no resolver "a serial with neither /dev/kgsl-3d0 nor /dev/mali0 must end in FAIL device: ... no Adreno or Mali counter path (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
phone "$SCRIPTS/ww-phone" KGSLTEST0001 "$T/o/k" examples/phone/alu.cl
[ "$rc" = 0 ] && [ "$(field gen)" = a7xx ] || no resolver "a serial outside the nicknames with kgsl (gpu_model Adreno735): want gen a7xx (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
phone "$SCRIPTS/ww-phone" MALITEST0001 "$T/o/m" examples/phone/alu.cl
[ "$rc" = 0 ] && [ "$(field gen)" = mali ] || no resolver "a serial with /dev/mali0: want gen mali (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
# every switched script resolves the same serial
for s in "ww-phone flip $T/o/a k.cl" "ww-perfetto flip $T/o/b k.cl" "ww-phone-race flip $T/o/c 1 $T/arms.tsv" "ww-phone-sustain flip $T/o/d k.cl" \
         "ww-ablate flip $T/o/e k.cl" "check-live-phone.sh flip" "check-live-phone.sh R5CTB2LHPDE"; do
  phone "$SCRIPTS/${s%% *}" ${s#* }
  [ "$rc" = 0 ] && [ "$(field serial)" = R5CTB2LHPDE ] && [ "$(basename "$(field lock)")" = phone-R5CTB2LHPDE.lock ] || no resolver "${s%% *} did not resolve flip to R5CTB2LHPDE and its one lock (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
done
# one lock per phone: a holder of the lock of the USB serial, or of the old lock of the wireless adb serial, excludes the other transport
trylock() {  # DEVICES-FILE: resolve flip and take its locks, waiting 1 s; rc and out
  rc=0; out=$(env PATH="$stub:$PATH" HOME="$root/$T/home" STUB_DEVICES="$1" WW_LOCK_DIR="$root/$T/locks" WW_ADB_TRIES=1 LOCK_WAIT=1 \
    timeout 20 bash -c '. "$1"; ww_resolve flip && ww_lock' _ "$SCRIPTS/ww-adb" 2>&1) || rc=$?
}
for hold in phone-R5CTB2LHPDE.lock phone-192.168.178.63:43633.lock; do
  flock -o "$T/locks/$hold" sleep 8 & hp=$!; sleep 0.5
  for devs in devices-flip-wifi.txt devices.txt; do
    trylock "$fx/$devs"; [ "$rc" = 1 ] && has "FAIL lock" || no resolver "$hold held, flip resolved from $devs: want FAIL lock (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
  done
  kill "$hp" 2> /dev/null || true; wait "$hp" 2> /dev/null || true
done
trylock "$fx/devices.txt"; [ "$rc" = 0 ] || no resolver "no holder: the lock must be free (exit $rc): $out"
DEV=flip phone "$SCRIPTS/ww-phone-ab" "$T/o/f" "$T/arms.tsv"
[ "$rc" = 0 ] && [ "$(field serial)" = R5CTB2LHPDE ] || no resolver "ww-phone-ab (DEV=flip) did not resolve R5CTB2LHPDE (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-200)"
if grep -E 'NOTIMEOUT|^(bash|ww-[a-z-]+|check-live-phone.sh) adb ' "$T/adb.log" > "$T/direct.txt"; then no resolver "an adb call ran without a host timeout: $(head -1 "$T/direct.txt")"; fi
if grep -E '> */sys|perfcounter' "$T/adb.log" > "$T/kgslw.txt"; then no resolver "a command writes to /sys (docs/DEVICES.md): $(head -1 "$T/kgslw.txt")"; fi

#@section end
[ "$bad" = 0 ] || exit 1
echo "ok capture: usb preferred, offline and unauthorized skipped, one lock per phone, verdict, warm args"

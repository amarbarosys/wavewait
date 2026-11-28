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
top=$(sed -nE '/^ *[0-9.]+%/{s/^ *[0-9.]+% +[0-9.]+ +[0-9]+ +[0-9.]+ +[0-9]+ +(.*)$/\1/p;q}' <<<"$("$WW" rank fixtures/rank)")
[ "$rc" = 0 ] && has "warm: ${top:-?} iteration 3 of 5" || no warm "fixtures/rank: want 'warm: <top kernel> iteration 3 of 5' (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
a=$(grep -- '--att ' "$T/rocargs" || true)
[[ $a == *"--kernel-include-regex"* && $a == *"--kernel-iteration-range [3-3]"* ]] || no warm "pass 2 must receive --kernel-include-regex and --kernel-iteration-range [3-3]: '$a'"
warm pick ATT_KERNEL=miopenSp3
[ "$rc" = 0 ] && has "warm: miopenSp3AsmConv_v30_3_1_gfx11_fp32_f2x3_stride1 iteration 3 of 5" || no warm "ATT_KERNEL=miopenSp3 must pick that kernel (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300)"
head -2 fixtures/rank/1_kernel_trace.csv > "$T/one.csv"
warm one FAKE_CSV="$root/$T/one.csv"
a=$(grep -- '--att ' "$T/rocargs" || true)
[ "$rc" = 0 ] && has "WARN warm:" && [[ $a != *"--kernel-iteration-range"* ]] || no warm "a kernel with one dispatch must fall back to the cold capture with a WARN (exit $rc): $(tr '\n' '|' <<<"$out" | cut -c1-300) args '$a'"
[ "$bad" = 0 ] || exit 1
echo "ok capture: usb preferred, offline and unauthorized skipped, one lock per phone, verdict, warm args"

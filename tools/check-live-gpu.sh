#!/usr/bin/env bash
# check-live-gpu.sh [STEP...]: the GPU side of wavewait on this machine, every step a short capture under .work/live-gpu/.
#   saxpy   examples/saxpy.hip under att-capture: `wavewait app` row with waves >= 4, mism 0, 28 table rows, AMD's decoder agrees
#   empty   tools/run_hsaco on a hipcc code object with grid 1 traces nothing: att-capture must end in `FAIL att: ... 0 with a wave on CU 3`
#   probes  probes/*.s built, each launched by the `Run:`/`Launch: run_hsaco ...` line of its own header under att-capture:
#           `PASS probe NAME: waves W, mism 0` or `FAIL probe NAME: reason`
#   warm    tools/att-warm.sh on examples/saxpy_loop.hip traces iteration N > 1, which is the Nth saxpy of the kernel trace;
#           prints the cold and the warm cycles of that kernel
# Default: every step. Exit 0 only when every step and every probe passed. Not a pass: PENDING (exit 0) when LIVE_GPU=0 or
# tools/doctor.sh fails (no GPU, no rocprofv3, no decoder). Runs itself under `gpu-wait run` (ATT_INNER=1 inside, as att-capture.sh).
# A FAIL kills a leftover rocprofv3 of these captures. A probe that fails on a walk defect belongs to src/: report it with its capture path.
set -euo pipefail
self=$(readlink -f "$0")
cd "$(dirname "$self")/.."
steps=("$@"); [ ${#steps[@]} -gt 0 ] || steps=(saxpy empty probes warm)
for s in "${steps[@]}"; do case $s in saxpy|empty|probes|warm) ;; *) echo "usage: check-live-gpu.sh [saxpy|empty|probes|warm ...]"; exit 2 ;; esac; done
[ "${LIVE_GPU:-1}" != 0 ] || { echo "PENDING live-gpu: LIVE_GPU=0 (not a pass)"; exit 0; }
mkdir -p .work/live-gpu
if ! tools/doctor.sh > .work/live-gpu/doctor.txt 2>&1; then
  echo "PENDING live-gpu: tools/doctor.sh fails ($(sed -n '/^FAIL/{p;q}' .work/live-gpu/doctor.txt)), not a pass"; exit 0
fi
if [ -z "${ATT_INNER:-}" ] && command -v gpu-wait > /dev/null; then
  exec gpu-wait run --timeout "${CHECK_TIMEOUT:-900}" --mem 8 --vram 2 --label check-live-gpu -- env ATT_INNER=1 "$self" "$@"
fi
here=$PWD; out=$here/.work/live-gpu
ww=${WAVEWAIT:-$here/build/wavewait}; hipcc=${HIPCC:-/opt/rocm/bin/hipcc}
bad=0
fail() { echo "FAIL $1: $2"; bad=1; }
trap 'pkill -KILL -f "rocprofv3 .*$out/" 2> /dev/null || true' EXIT   # a capture that hung must not keep the card
firstfail() { sed -n '/^FAIL/{p;q}' <<<"$1" | cut -c1-300; }
# the app list rows (name, cycles, waves, open, mism, dispatch), anchored at the right end: names and causes hold spaces
rows() { { "$ww" app "$1" --allow-mism 2> /dev/null || true; } | sed -nE 's/^(.*[^ ]) +([0-9]+) +([0-9]+) +[^0-9]*[^0-9 ] +([0-9]+) +([0-9]+) +([0-9]+)$/\1\t\2\t\3\t\4\t\5\t\6/p'; }
row() { rows "$1" | awk -F'\t' -v k="$2" '$1 == k {print; exit}'; }   # RUN KERNEL: the first row of that kernel
cap() { rm -rf "$1" "$1.log" "$1.rank" "$1.rank.log"; }
hip() { "$hipcc" --offload-arch=gfx1100 -O3 -w "$@"; }

step_saxpy() {
  local r=$out/saxpy o r1 waves mism n
  cap "$r"
  hip examples/saxpy.hip -o "$r.exe" 2> "$r.hipcc.txt" || { fail saxpy "hipcc: $(sed -n '1p' "$r.hipcc.txt")"; return; }
  o=$(tools/att-capture.sh "$r" -- "$r.exe" 2>&1) || { fail saxpy "att-capture: $(firstfail "$o")"; return; }
  r1=$(row "$r" saxpy); [ -n "$r1" ] || { fail saxpy "no saxpy row in wavewait app $r"; return; }
  IFS=$'\t' read -r _ _ waves _ mism n <<<"$r1"
  [ "$waves" -ge 4 ] || { fail saxpy "$waves waves on CU 3, want 4 or more (capture $r)"; return; }
  [ "$mism" = 0 ] || { fail saxpy "mism $mism (a walk defect: report with capture $r)"; return; }
  "$ww" app "$r" --dispatch "$n" --allow-mism --json > "$r.json" || { fail saxpy "wavewait app --dispatch $n --json"; return; }
  nrows=$(python3 -I -c "import json,sys; print(len(json.load(open(sys.argv[1]))['rows']))" "$r.json")
  [ "$nrows" = 28 ] || { fail saxpy "$nrows table rows, want 28 (capture $r)"; return; }
  o=$(python3 tools/amd_oracle.py "$r.json" "$r"/ui_output_*_dispatch_"$n"/code.json 2>&1) || { fail saxpy "AMD's decoder disagrees: $o"; return; }
  echo "PASS saxpy: 28 rows, mism 0, oracle ok"
}

step_empty() {
  local r=$out/empty o rc=0
  cap "$r"
  hip --cuda-device-only --no-gpu-bundle-output -c examples/saxpy.hip -o "$r.hsaco" 2> "$r.hipcc.txt" || { fail empty "hipcc: $(sed -n '1p' "$r.hipcc.txt")"; return; }
  o=$(tools/att-capture.sh "$r" -- tools/run_hsaco "$r.hsaco" saxpy 1 256 4096 4096 4096 2>&1) || rc=$?
  if [ "$rc" = 1 ] && [[ $o == *"FAIL att: "*"0 with a wave on CU 3"* ]]; then echo "PASS empty: grid 1 refused"
  else fail empty "grid 1 must end in 'FAIL att: ... 0 with a wave on CU 3' (exit $rc): $(tr '\n' '|' <<<"$o" | cut -c1-300)"; fi
}

step_probes() {
  local p=$out/probes f name line hs sym grid block args r o rc r1 waves open mism
  if ! probes/build.sh "$p" > "$out/probes-build.log" 2>&1; then fail probes "probes/build.sh: $(sed -n '/^FAIL/{p;q}' "$out/probes-build.log")"; return; fi
  for f in probes/*.s; do
    name=$(basename "$f" .s); r=$out/probe-$name
    line=$(sed -nE '/(Run|Launch): run_hsaco /{s/.*(Run|Launch): run_hsaco //p;q}' "$f")
    [ -n "$line" ] || { fail "probe $name" "no 'Run: run_hsaco ...' line in its header"; continue; }
    read -r hs sym grid block args <<<"$line"
    # 192 workgroups of one wave: the dispatcher may leave CU 3 without one (gap_exec0 did, then landed 3 times in 3), so up to 3 captures
    for try in 1 2 3; do
      cap "$r"; rc=0; o=$(tools/att-capture.sh "$r" -- tools/run_hsaco "$p/$hs" "$sym" "$grid" "$block" $args 2>&1) || rc=$?
      [ "$rc" = 1 ] && [[ $o == *"0 with a wave on CU 3"* ]] || break
    done
    if [ "$rc" != 0 ]; then
      amd=$(ls "$r"/*/se0_sm3_*_wv*.json 2> /dev/null | wc -l)
      fail "probe $name" "att-capture exit $rc after $try capture(s): $(firstfail "$o")$([ "$amd" = 0 ] || echo " (AMD's decoder has $amd wave(s) on CU 3 that wavewait does not walk: a walk defect of src/, capture $r)")"; continue
    fi
    r1=$(row "$r" "$sym"); [ -n "$r1" ] || { fail "probe $name" "no row for $sym in wavewait app $r"; continue; }
    IFS=$'\t' read -r _ _ waves open mism _ <<<"$r1"
    [ "$waves" -ge 1 ] || { fail "probe $name" "0 waves on CU 3 (capture $r)"; continue; }
    [ "$mism" = 0 ] && [ "$open" = 0 ] || { fail "probe $name" "mism $mism, open $open (capture $r): a walk defect of src/, report it"; continue; }
    echo "PASS probe $name: waves $waves, mism 0"
  done
}

step_warm() {
  local r=$out/warm c=$out/warm-cold o r1 cold warm wd mid n want
  cap "$r"; cap "$c"
  hip examples/saxpy_loop.hip -o "$r.exe" 2> "$r.hipcc.txt" || { fail warm "hipcc: $(sed -n '1p' "$r.hipcc.txt")"; return; }
  o=$(ATT_KERNEL=saxpy tools/att-capture.sh "$c" -- "$r.exe" 2>&1) || { fail warm "cold att-capture: $(firstfail "$o")"; return; }
  cold=$(row "$c" saxpy | cut -f2); [ -n "$cold" ] || { fail warm "no saxpy row in the cold capture $c"; return; }
  o=$(ATT_KERNEL=saxpy tools/att-warm.sh "$r" -- "$r.exe" 2>&1) || { fail warm "att-warm: $(firstfail "$o")"; return; }
  [[ $o =~ warm:\ saxpy\ iteration\ ([0-9]+)\ of\ ([0-9]+) ]] || { fail warm "no 'warm: saxpy iteration N of M' line: $(tr '\n' '|' <<<"$o" | cut -c1-300)"; return; }
  mid=${BASH_REMATCH[1]} n=${BASH_REMATCH[2]}
  [ "$mid" -gt 1 ] || { fail warm "iteration $mid is not above 1"; return; }
  r1=$(row "$r" saxpy); [ -n "$r1" ] || { fail warm "no saxpy row in the warm capture $r"; return; }
  IFS=$'\t' read -r _ warm _ _ _ wd <<<"$r1"
  # the traced dispatch must be the mid-th saxpy of the kernel trace pass 1 wrote
  want=$(python3 -I - "$r.rank" "$mid" <<'PY'
import csv, glob, sys
f = glob.glob(sys.argv[1] + "/**/*_kernel_trace.csv", recursive=True)[0]
rows = sorted((r for r in csv.DictReader(open(f)) if r["Kernel_Name"] == "saxpy"), key=lambda r: int(r["Start_Timestamp"]))
print(rows[int(sys.argv[2]) - 1]["Dispatch_Id"])
PY
) || { fail warm "cannot read the kernel trace under $r.rank"; return; }
  [ "$wd" = "$want" ] || { fail warm "traced dispatch $wd, the kernel trace puts saxpy iteration $mid at dispatch $want"; return; }
  echo "PASS warm: iteration $mid of $n (saxpy cold $cold cycles, warm $warm cycles)"
}

for s in "${steps[@]}"; do "step_$s"; done
[ "$bad" = 0 ] || exit 1
echo "ok live-gpu: ${steps[*]}"

#!/usr/bin/env bash
# check-live-phone.sh [DEV] [freeze]: re-record the probes on DEV (oneplus: Adreno 640, samsung: Mali Bifrost) and check
# each top cause; gemv_best (the per-GPU pick, gemv_best.adreno.cl or gemv_best.cl) must give checksum -4153.16.
# Prints the busy-cycles diff against fixtures/DEV-* where one exists. `freeze` rewrites those fixtures.
# Not attached = PENDING, exit 0 (wireless debugging turns off on every reboot), not a pass.
set -euo pipefail
cd "$(dirname "$0")/.."
dev=${1:-oneplus}; [ "$dev" = freeze ] && dev=oneplus && set -- oneplus freeze
. scripts/ww-adb
# DEV: a nickname or any adb serial; the probe set follows the GPU family (scripts/ww-adb resolves it: only entries in state `device`)
rc=0; WW_QUIET=1 ww_resolve "$dev" || rc=$?
[ "$rc" != 4 ] || { echo "PENDING ${WW_ERR#FAIL adb: }"; exit 0; }
[ "$rc" = 0 ] || { echo "$WW_ERR"; exit 1; }
fx=${WW_NICK:-$dev}  # fixtures/$fx-PROBE: by nickname, whichever way the phone was named
case $WW_GEN in
  # probe:expected-top-cause:MB; "-" = recorded, not asserted (docs/DEVICES.md says why)
  a6xx) probes="alu:alu:1 stream:mem:4 efu:efu:1 branch:-:1 fetch:-:1" ;;
  mali) probes="alu:alu:1 stream:wait:4 efu:alu:1 branch:-:1" ;;
  *) probes=run-only ;;
esac
if [ "$probes" = run-only ]; then  # counters closed (docs/DEVICES.md): result + time only, empty counter list = no KGSL slot taken
  s=$WW_SERIAL t=/data/local/tmp/ww
  ww_lock || exit 1  # one GPU: every run holds the phone lock
  # the per-generation pick as ww-phone resolves it (gemv_best.a7xx.cl, .a8xx.cl, else .adreno.cl), with the kernel's own args
  k=examples/phone/gemv_best.$WW_GEN.cl; [ -f "$k" ] || k=examples/phone/gemv_best.adreno.cl; b=$(basename "$k")
  a=$(sed -n 's|^// wwk args[^:]*: *||p' "$k" | head -1 | sed 's/  *(.*$//'); [ -n "$a" ] || { echo "FAIL live: no '// wwk args:' line in $k"; exit 1; }
  ww_adb 20 shell "mkdir -p $t; : > $t/empty.list" && ww_adb 30 push build/wwk "$k" $t/ >/dev/null
  o=$(ww_adb 120 shell "cd $t; timeout 20 ./wwk run $b 1 1 k.bin empty.list $a chk 2>&1 | grep checksum; for r in 1 2 3; do timeout 15 ./wwk run $b 20 1 k.bin empty.list $a warm=1 2>&1 | grep gpu_us; done")
  ww_adb 10 shell 'pidof wwk' >/dev/null && { echo "FAIL leftover: wwk still running on $dev"; exit 1; }
  grep -q $'^checksum\t-4153.16\t' <<<"$o" || { echo "FAIL live: $dev gemv_best checksum: $(grep checksum <<<"$o")"; exit 1; }
  echo "$b: checksum -4153.16, best $(awk '$1 == "gpu_us" {v=$2/20; if(!m||v<m)m=v} END{printf "%.0f", m}' <<<"$o") us/run after 1 s of warm-up (GPU event time; no counters: closed without root)"
  echo "ok live: $dev (run-only)"; exit 0
fi
mkdir -p .work/live
for p in $probes; do
  k=${p%%:*} want=$(cut -d: -f2 <<<"$p") mb=${p##*:} out=.work/live/$dev-$k
  rm -rf "$out"; timeout 240 scripts/ww-phone "$dev" "$out" "examples/phone/$k.cl" 5 "$mb" > "$out.log" 2>&1 || { echo "FAIL live: ww-phone $dev $k ($(tail -1 "$out.log"))"; exit 1; }
  got=$(grep '^top cause' "$out.log" | cut -d' ' -f3)
  [ "$want" = - ] || [ "$got" = "$want" ] || { echo "FAIL live: $dev $k top cause is $got, want $want"; exit 1; }
  echo "$k: top $got$([ "$want" = - ] && echo ' (not asserted)' || true)"
  [ -d "fixtures/$fx-$k" ] && build/wavewait phone-diff "fixtures/$fx-$k" "$out" | sed -n 2p
  [ "${2:-}" = freeze ] && mkdir -p "fixtures/$fx-$k" && cp "$out"/{counters.tsv,run.txt,list,meta.txt} "fixtures/$fx-$k/" && { [ ! -f "$out/causes.tsv" ] || cp "$out/causes.tsv" "fixtures/$fx-$k/"; }
done
if [ "$WW_GEN" = mali ]; then  # Mali shows divergence as its own cause
  b=$(awk '$1=="branch"{print $2+0}' <(build/wavewait phone ".work/live/$dev-branch"))
  [ "${b:-0}" -ge 30 ] || { echo "FAIL live: samsung branch share $b %, want >= 30"; exit 1; }
  echo "branch: share $b %"
fi
out=.work/live/$dev-gemv
timeout 240 scripts/ww-phone "$dev" "$out" examples/phone/gemv_best.cl 2 1 -- auto chk > "$out.log" 2>&1 || { echo "FAIL live: gemv_best ($(tail -1 "$out.log"))"; exit 1; }
grep -q $'^checksum\t-4153.16\t' "$out/run.txt" || { echo "FAIL live: gemv_best checksum $(grep checksum "$out/run.txt")"; exit 1; }
echo "gemv_best: $(grep -o 'gemv_best[.a-z]*cl' "$out.log" | head -1 || echo gemv_best.cl), checksum -4153.16, top $(grep '^top cause' "$out.log" | cut -d' ' -f3)"
echo "ok live: $dev${2:+ (fixtures frozen)}"

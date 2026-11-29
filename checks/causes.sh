#!/usr/bin/env bash
# The cause of every issue, checked by an independent oracle: awk recomputes the cycles per cause from the
# WAVEWAIT_PACKETS=all dump (slot, time, delta, charged delta, pc, size, text of every walked issue) and must equal the
# --causes summary, cause by cause. Also: the causes sum to the grand total, one wave slot has no queue wait, and an empty
# trace says why. WW (default build/wavewait), from the repo root, CPU only, files under .work/.
set -euo pipefail
cd "$(dirname "$0")/.."
WW=${WW:-build/wavewait}
rc=0
fail() { echo "FAIL $1: $2"; rc=1; }
mkdir -p .work/causes
oracle() { # dump of WAVEWAIT_PACKETS=all on stdin -> "cause cycles" lines, the rules of README ### --causes
  awk '
  function hex(s,  i, c, v) { v = 0; s = tolower(substr(s, 3)); for (i = 1; i <= length(s); i++) { c = index("0123456789abcdef", substr(s, i, 1)) - 1; v = v * 16 + c } return v }
  function text_cause(t) {
    if (t ~ /^s_barrier/) return "barrier"
    if (t ~ /^s_waitcnt_depctr/) return "depctr"
    if (t ~ /^s_waitcnt/) { vm = (t ~ /vmcnt|vscnt/); lg = (t ~ /lgkmcnt/); return vm && lg ? "mem+lds/smem" : (vm ? "mem" : "lds/smem") }
    if (t ~ /^v_/) return "valu dep"
    if (t ~ /^ds_/) return "lds queue"
    if (t ~ /^s_/) return "salu dep"
    return "vmem issue"
  }
  /^WAVE / { split($3, a, "="); first[a[2]] = 1; next }
  /^PKT / {
    split($2, a, "="); t = a[2]; split($3, a, "="); w = a[2]; split($4, a, "="); d = a[2]; split($5, a, "="); c = a[2]
    split($6, a, "="); pc = hex(a[2]); split($7, a, "="); sz = a[2]
    x = $0; sub(/^([^ ]+ ){10}/, "", x)
    if (t != lastt) { if (lastt >= 0) busy++; lastt = t }   # busy: cycles that issued, closed when time moves on
    stat = text_cause(x); wait = (x ~ /^s_waitcnt|^s_barrier/)
    line = (pc % 128 == 0) || int(pc / 128) != int((pc + sz - 1) / 128)
    if (first[w]) z = "wave start"
    else if (wait) z = stat
    else if (c <= 8) z = "issue"
    else if (c >= 150 && line) z = "fetch"
    else if (2 * (busy - last[w]) >= d - 1) z = "issue wait"
    else z = stat
    first[w] = 0
    cyc[z] += c; total += c
    if (d > c) { cyc[ptxt[w]] += d - c; total += d - c }   # the wait before held the wave: its own cause
    last[w] = busy + 1; ptxt[w] = stat
  }
  BEGIN { lastt = -1 }
  END { for (z in cyc) print z "\t" cyc[z]; print "TOTAL\t" total }'
}
summary() { # --causes summary lines "cycles pct% name" -> "name<TAB>cycles"
  awk '/^cycles by cause/{f=1;next} /^cycles by function|^$/{if(f&&n)f=0} f && NF>=3 && $2 ~ /%$/ {n=1; v=$1; $1=""; $2=""; sub(/^ +/, ""); print $0 "\t" v}'
}
for f in "app_ts 4127" "app_mega 4127" "app_div 1"; do set -- $f
  d=fixtures/$1; n=$2
  WAVEWAIT_PACKETS=all "$WW" app "$d" --dispatch "$n" --causes --top 0 > ".work/causes/$1.dump" || { fail causes "$1: $WW app failed"; continue; }
  oracle < ".work/causes/$1.dump" | sort > ".work/causes/$1.oracle"
  summary < ".work/causes/$1.dump" | sort > ".work/causes/$1.got"
  grand=$("$WW" app "$d" --dispatch "$n" --json | awk -F'[:,]' '/"grand"/{print $2+0}')
  want=$(grep -v '^TOTAL' ".work/causes/$1.oracle" || true)
  [ -n "$want" ] || { fail causes "$1: the oracle read no issue from the dump"; continue; }
  if [ "$want" != "$(cat ".work/causes/$1.got")" ]; then
    fail causes "$1 dispatch $n: cycles per cause differ from the oracle: $(diff <(echo "$want") ".work/causes/$1.got" | grep '^[<>]' | tr '\t\n' ' ')"
  fi
  tot=$(awk -F'\t' '/^TOTAL/{print $2}' ".work/causes/$1.oracle"); sum=$(awk -F'\t' '{t+=$2} END{print t}' ".work/causes/$1.got")
  [ "$tot" = "$grand" ] && [ "$sum" = "$grand" ] || fail causes "$1: causes sum to $sum, oracle total $tot, grand $grand"
done
# one wave slot has nothing to queue behind: 0 cycles of issue wait; the 8 waves of the saxpy dispatch give the oracle's number
q=$(WAVEWAIT_ONLY=0 "$WW" app fixtures/app --dispatch 1 --causes --top 0 | summary | awk -F'\t' '$1=="issue wait"{print $2+0}')
[ -z "$q" ] || [ "$q" = 0 ] || fail causes "WAVEWAIT_ONLY=0 saxpy: $q cycles of issue wait, want 0"
WAVEWAIT_PACKETS=all "$WW" app fixtures/app --dispatch 1 --causes --top 0 > .work/causes/saxpy8.dump
want=$(oracle < .work/causes/saxpy8.dump | awk -F'\t' '$1=="issue wait"{print $2+0}')
got=$(summary < .work/causes/saxpy8.dump | awk -F'\t' '$1=="issue wait"{print $2+0}')
[ "${want:-0}" -gt 0 ] && [ "${want:-0}" = "${got:-0}" ] || fail causes "saxpy 8 waves: issue wait oracle '${want:-}', summary '${got:-}' (want equal and above 0)"
# an empty trace says why: the capture dirs below hold saxpy_att's code map and a blob that has no instruction packet
# (the runtime fill dispatch's .att of fixtures/app, an empty file, a cut of saxpy_att's blob after waves started on
# other CUs, and after waves started on CU 3 itself)
t=.work/causes/empty; rm -rf "$t"; mkdir -p "$t"; cp fixtures/saxpy_att/pcmap.tsv "$t/"
trace_text() { # NAME BLOB WANT-REGEX
  local o r=0; o=$("$WW" "$t" --top 0 2>&1) || r=$?
  [ "$r" = 1 ] && grep -qE "$3" <<<"$o" || fail trace-text "$1: exit $r, want exit 1 and /$3/, got: $o"
  grep -qE 'SQTT_WGP_PROBE|export\.py' <<<"$o" && fail trace-text "$1: names a retired path: $o" || true
}
cp fixtures/app/hercule/*_2.att "$t/blob_0.bin"
trace_text "fill dispatch" x '^FAIL trace: no instruction packets: no wave started in the trace: launch 192 or more workgroups.*tools/att-capture\.sh \(README Limits\)$'
: > "$t/blob_0.bin"
trace_text "empty blob" x '^FAIL trace: no instruction packets: no wave started in the trace'
head -c 1200 fixtures/saxpy_att/blob_0.bin > "$t/blob_0.bin"
trace_text "waves elsewhere" x '^FAIL trace: no instruction packets: 10 waves started on CU 9,10, 0 on CU 3 \(the only CU that emits instruction tokens\): launch 192 or more workgroups, capture with tools/att-capture\.sh \(README Limits\)$'
head -c 1500 fixtures/saxpy_att/blob_0.bin > "$t/blob_0.bin"
trace_text "waves on CU 3" x ' 8 on CU 3, but none issued an instruction token: the capture did not trace CU 3 \(rocprofv3 --att-target-cu 3, tools/att-capture\.sh, README Limits\)$'
exit $rc

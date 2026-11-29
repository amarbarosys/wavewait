#!/usr/bin/env bash
# snapshot.sh WW OUTDIR: every output a walk change can move, one file per (input, flags) and one sha256 manifest.
# Run it on two binaries and diff the two manifests: a change that must not move a number leaves the diff empty.
# Capture dirs: the six per-kernel fixtures. App run dirs: every fixtures/app_* (the .gz ones unpacked as check.sh does),
# the run's own list and every dispatch with cycles, each with the same flags.
set -euo pipefail
cd "$(dirname "$0")/../.."
WW=$(readlink -f "${1:?usage: snapshot.sh WW OUTDIR}"); OUT=${2:?usage: snapshot.sh WW OUTDIR}
rm -rf "$OUT"; mkdir -p "$OUT/.gz"; OUT=$(readlink -f "$OUT")
FLAGS=("--top 0" "--causes --top 0" "--json" "--hints" "--loops" "--exposed" "--by-class")
jobs="$OUT/.jobs"; : > "$jobs"
for d in saxpy_cu saxpy_att saxpy_g saxpy_renamed probe gemv_q4k; do
  for f in "${FLAGS[@]}"; do echo "${d}_${f// /_}|fixtures/$d $f" >> "$jobs"; done
done
for d in fixtures/app_*; do
  n=$(basename "$d"); src=$d
  if find "$d" -name '*.gz' -print -quit | grep -q .; then  # drain: -quit keeps grep from SIGPIPE-ing find
    src="$OUT/.gz/$n"; mkdir -p "$src"; cp -r "$d/." "$src/"; find "$src" -name '*.gz' -exec gunzip {} +
  fi
  echo "$n|app $src" >> "$jobs"
  for k in $("$WW" app "$src" | awk '$2 ~ /^[0-9]+$/ && $2 > 0 && $NF ~ /^[0-9]+$/ {print $NF}'); do
    for f in "${FLAGS[@]}"; do echo "${n}_d${k}_${f// /_}|app $src --dispatch $k $f" >> "$jobs"; done
  done
done
run() { local name=${1%%|*} args=${1#*|} rc=0; "$WW" $args > "$OUT/$name.txt" 2>&1 || rc=$?; echo "exit $rc" >> "$OUT/$name.txt"; }
export -f run; export WW OUT
xargs -d '\n' -P "$(nproc)" -I{} bash -c 'run "$1"' _ {} < "$jobs"
rm -f "$jobs"; rm -rf "$OUT/.gz"
(cd "$OUT" && sha256sum -- *.txt > manifest)
echo "snapshot: $(wc -l < "$OUT/manifest") files, manifest $OUT/manifest"

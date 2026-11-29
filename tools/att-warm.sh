#!/usr/bin/env bash
# att-warm.sh RUNDIR -- CMD [ARGS...]: an ATT capture of the hottest kernel of CMD at its middle iteration, so it runs warm.
# rocprofv3 traces the FIRST dispatch of a kernel, and that one is cold (clocks, caches): docs/pytorch.md found lds/smem where
# the warm dispatch waits on a barrier. Two passes, one gpu-wait job:
#   1. CMD under `rocprofv3 --kernel-trace --output-format csv` into RUNDIR.rank; `wavewait rank` names the kernel and its `mid`
#      (ATT_KERNEL, a regex on the kernel name, picks another kernel than the top one);
#   2. tools/att-capture.sh RUNDIR with ATT_KERNEL set to that kernel and `--kernel-iteration-range [mid-mid]`.
# Prints `warm: KERNEL iteration MID of N`. A kernel with one dispatch has no warm one: `WARN warm: ...` and the cold capture.
# Both passes assume CMD launches the same kernels in the same order twice. Env: every ATT_* of att-capture.sh (ATT_EXTRA goes
# to both passes: put `--preload librocprofiler-sdk.so` there for torch), ATT_TIMEOUT per pass, WAVEWAIT (default build/wavewait).
set -euo pipefail
[ $# -ge 3 ] && [ "$2" = -- ] || { echo "usage: att-warm.sh RUNDIR -- CMD [ARGS...]"; exit 2; }
run=$1; shift 2
here=$(cd "$(dirname "$0")/.." && pwd)
tmo=${ATT_TIMEOUT:-300}
if [ -z "${ATT_INNER:-}" ] && [ -z "${ATT_NO_GPU_WAIT:-}" ] && command -v gpu-wait > /dev/null; then  # both passes are one GPU job
  fwd=(); for v in "${!ATT_@}"; do fwd+=("$v=${!v}"); done  # gpu-wait's job does not inherit this shell's env
  exec gpu-wait run --timeout $((2 * tmo + 60)) --vram 2 --mem "${ATT_MEM:-8}" --label att-warm -- env ATT_INNER=1 "${fwd[@]}" "$0" "$run" -- "$@"
fi
rocprof=${ATT_ROCPROF:-$(command -v rocprofv3 || echo /opt/rocm/bin/rocprofv3)}
[ -x "$rocprof" ] || { echo "FAIL warm: no rocprofv3 ($rocprof)"; exit 1; }
wwb=${WAVEWAIT:-$here/build/wavewait}
[ -x "$wwb" ] || { echo "FAIL warm: no $wwb (pixi run check builds it)"; exit 1; }
if [ -e "$run.rank" ] || { [ -d "$run" ] && [ -n "$(ls -A "$run")" ]; }; then echo "FAIL warm: $run or $run.rank exists (a second capture would mix with the first)"; exit 1; fi
mkdir -p "$(dirname "$run")"
log=$run.rank.log; rm -f "$log"
read -ra extra <<<"${ATT_EXTRA:-}"
set -m  # pass 1 is its own process group: one kill takes rocprofv3, its tool processes and the program
timeout -s KILL "$tmo" "$rocprof" --kernel-trace --output-format csv "${extra[@]}" -d "$run.rank" -- "$@" > "$log" 2>&1 &
pid=$!
rc=0; { wait "$pid"; } 2> /dev/null || rc=$?
kill -KILL -- "-$pid" 2> /dev/null || true
[ "$rc" != 137 ] || { echo "FAIL warm: pass 1 killed after $tmo s (ATT_TIMEOUT), log $log"; exit 1; }
[ "$rc" = 0 ] || { echo "FAIL warm: pass 1 rocprofv3 exit $rc, log $log"; exit 1; }
rank=$("$wwb" rank "$run.rank" --wide 2>&1)  # --wide: the full kernel names (the text cuts them to the terminal width) || { echo "FAIL warm: wavewait rank $run.rank: $(head -1 <<<"$rank")"; exit 1; }
# rank rows: share ms n avg-us mid kernel (kernel names hold spaces): n, mid and the name, tab separated
rows=$(sed -nE 's/^ *[0-9.]+% +[0-9.]+ +([0-9]+) +[0-9.]+ +([0-9]+) +(.*)$/\1\t\2\t\3/p' <<<"$rank")
pick=$(awk -F'\t' -v re="${ATT_KERNEL:-}" 're == "" || $3 ~ re {print; exit}' <<<"$rows")
[ -n "$pick" ] || { echo "FAIL warm: no kernel in $run.rank${ATT_KERNEL:+ matches '$ATT_KERNEL'}"; exit 1; }
IFS=$'\t' read -r n mid name <<<"$pick"
export ATT_KERNEL=${ATT_KERNEL:-$(sed -e 's/[][(){}.*+?^$|\\]/\\&/g' <<<"$name")}  # the picked kernel as a regex
if [ "$n" -le 1 ]; then
  echo "WARN warm: $name has one dispatch, so no warm one: the capture below is the cold dispatch"
else
  echo "warm: $name iteration $mid of $n"
  export ATT_EXTRA="${ATT_EXTRA:+$ATT_EXTRA }--kernel-iteration-range [$mid-$mid]"
fi
exec "$here/tools/att-capture.sh" "$run" -- "$@"

#!/usr/bin/env bash
# CPU-only check of the command line: every failure is a FAIL line with exit 1, every output has a JSON form, the
# text outputs stay as they were. WW picks the binary (default build/wavewait). Prints one FAIL line per defect.
set -euo pipefail
cd "$(dirname "$0")/.."
W=${WW:-build/wavewait}
G=checks/golden
O=.work/p2/cli
rm -rf "$O"; mkdir -p "$O"
[ -x "$W" ] || { echo "FAIL cli: $W is not built (pixi run check)"; exit 1; }
bad=0
fail() { echo "FAIL $1: $2"; bad=$((bad + 1)); }
# run NAME ARGS...: stdout and stderr to $O/NAME.out, the exit code to $O/NAME.rc
run() { local n=$1 rc=0; shift; "$W" "$@" >"$O/$n.out" 2>&1 || rc=$?; echo "$rc" >"$O/$n.rc"; }
rc() { cat "$O/$1.rc"; }
first() { head -n 1 "$O/$1.out"; }
has() { local r=0; grep -qF -- "$2" "$O/$1.out" || r=$?; return $r; }
parses() { python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$O/$1.out" >/dev/null 2>&1; }
# py NAME CODE: CODE sees d = the JSON of $O/NAME.out; it prints nothing and exits 0 when the claim holds
py() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); '"$2" "$O/$1.out" >"$O/py.err" 2>&1; }
fail_line() { # NAME STEP: a failure that must be one FAIL line, exit 1, no Mojo text
  local n=$1 s=$2
  [ "$(rc "$n")" = 1 ] || fail "$s" "$n: exit $(rc "$n"), want 1"
  case "$(first "$n")" in FAIL\ *) ;; *) fail "$s" "$n: first line '$(first "$n" | cut -c1-60)' is not a FAIL line" ;; esac
  ! has "$n" "Unhandled exception" || fail "$s" "$n: Mojo exception text reaches the user"
}
args_fail() { # NAME STEP: a command line the parser must refuse
  [ "$(rc "$1")" = 1 ] || fail "$2" "$1: exit $(rc "$1"), want 1"
  case "$(first "$1")" in "FAIL args:"*) ;; *) fail "$2" "$1: first line '$(first "$1" | cut -c1-60)', want FAIL args: ..." ;; esac
}

# 1. missing positional arguments print usage and exit 1, never an assert
for c in occ app diff budget rank phone phone-diff phone-budget "diff fixtures/saxpy_cu" "budget fixtures/budget/saxpy_cu.budget" "phone-diff fixtures/oneplus-alu"; do
  n="pos-${c//[ \/]/_}"; run "$n" $c
  { [ "$(rc "$n")" = 1 ] && has "$n" usage && ! has "$n" "Assert"; } || fail args "'$c': exit $(rc "$n"), want 1 and a usage line"
done

# 2. input errors are FAIL lines
run nodir .work/p2/nonexistent; fail_line nodir input
run topabc fixtures/saxpy_cu --top abc; fail_line topabc input
run nodir_app app .work/p2/nonexistent; fail_line nodir_app input
run nodir_rank rank .work/p2/nonexistent; fail_line nodir_rank input
run nodir_diff diff .work/p2/nonexistent fixtures/saxpy_cu; fail_line nodir_diff input
run nobudget budget .work/p2/none.budget fixtures/saxpy_cu; fail_line nobudget input
run noco occ .work/p2/none.co; fail_line noco input
run nophone phone .work/p2/nonexistent; fail_line nophone input
run nopcmap fixtures/app; fail_line nopcmap input
has nopcmap "no pcmap.tsv in fixtures/app" || fail input "the missing pcmap.tsv line does not name the dir and the way out"
run sim sim; [ "$(rc sim)" = 2 ] || fail exit "sim exits $(rc sim), want 2"

# 3. the parser: unknown flags, missing values, wrong numbers, extra arguments, two outputs
run bogus fixtures/saxpy_cu --bogus-flag; args_fail bogus args
run noval app fixtures/app --dispatch; args_fail noval args
run noval2 fixtures/saxpy_cu --top; args_fail noval2 args
run badnum app fixtures/app --dispatch x1; args_fail badnum args
run hl fixtures/saxpy_cu --hints --loops; args_fail hl args
run extra fixtures/saxpy_cu fixtures/saxpy_cu; args_fail extra args
run rbogus rank fixtures/rank --bogus; args_fail rbogus args
run kcap fixtures/saxpy_cu --kernel x; args_fail kcap args
run dpair diff fixtures/saxpy_cu fixtures/saxpy_att --top abc; args_fail dpair args

# 4. --json parses on every output
js() { local n=$1; shift; run "$n" "$@"; parses "$n" || fail json "'$*' does not print JSON (exit $(rc "$n"): $(first "$n" | cut -c1-60))"; }
js j-hints fixtures/saxpy_cu --hints --json
js j-loops fixtures/saxpy_cu --loops --json
js j-exposed fixtures/saxpy_cu --exposed --json
js j-byline fixtures/saxpy_g --by-line --json
js j-app app fixtures/app --json
js j-appone app fixtures/app --kernel saxpy --hints --json
js j-rank rank fixtures/rank --json
js j-occ occ fixtures/occ/occ-cu.co --json
js j-budget budget fixtures/budget/saxpy_cu.budget fixtures/saxpy_cu --json
js j-phone phone fixtures/oneplus-alu --json
js j-pbudget phone-budget fixtures/oneplus-alu fixtures/oneplus-alu/kernel.budget --json
js j-pdiff phone-diff fixtures/oneplus-alu fixtures/oneplus-stream --json

# 5. the table JSON keeps its keys and gains the scalar keys at the end, and each view adds its own key
run j-table fixtures/saxpy_cu --json
py j-table '
k=list(d); base=["dir","waves","grand","exposed","idle","tail","span","rows","causes","classes"]
assert k[:10]==base, k; assert k[10:16]==["schema","kernel","mism","open","first_mismatch","functions"], k
assert list(d["rows"][0])[:3]==["pc","text","waves"]; assert d["grand"]==12897; assert d["mism"]==0' || fail json "saxpy_cu --json keys: $(head -c 200 "$O/py.err")"
py j-hints 'assert d["grand"]==12897 and isinstance(d["hints"],list)' || fail json "--hints --json has no hints list"
py j-loops 'assert isinstance(d["loops"],list)' || fail json "--loops --json has no loops list"
py j-exposed 'assert len(d["exposed_rows"])==len(d["rows"]) and "exposed" in d["exposed_rows"][0]' || fail json "--exposed --json has no exposed_rows"
py j-byline 'assert sum(x["cycles"] for x in d["lines"])==d["grand"] and len(d["lines"])>1' || fail json "--by-line --json lines do not add up to grand"
py j-app 'a=d["dispatches"]; assert len(a)==2 and set(a[0])>={"kernel","cycles","waves","top_cause","open","mism","dispatch"}; assert a[0]["kernel"]=="saxpy" and a[0]["cycles"]>0' || fail json "app --json dispatch objects"
py j-rank 'k=d["kernels"]; assert len(k)>=10 and max(len(x["name"]) for x in k)>400, "names cut"; assert set(k[0])>={"name","share","ms","n","avg_us","mid"}' || fail json "rank --json kernels (full names)"
py j-occ 'k=d["kernels"]; assert k and set(k[0])>={"name","waves","limit"}' || fail json "occ --json kernels"
py j-budget 'assert d["verdict"]=="ok" and d["rules"] and set(d["rules"][0])>={"rule","limit","have","over"}' || fail json "budget --json verdict"
run j-budget-over budget fixtures/budget/saxpy_cu.budget fixtures/saxpy_cu --json
printf 'cycles 1\n' >"$O/tight.budget"
run j-budget-over budget "$O/tight.budget" fixtures/saxpy_cu --json
{ [ "$(rc j-budget-over)" = 1 ] && py j-budget-over 'assert d["verdict"]=="over" and d["rules"][0]["over"] is True'; } || fail json "budget --json of a broken rule: exit $(rc j-budget-over), verdict"

# 6. phone JSON: the top cause and the shares equal the text table
for p in oneplus-alu oneplus-stream oneplus-efu samsung-alu samsung-branch; do
  run "pt-$p" phone "fixtures/$p"; run "pj-$p" phone "fixtures/$p" --json
  top=$(sed -n 's/^top cause: \([a-z]*\) .*/\1/p' "$O/pt-$p.out")
  [ -n "$top" ] || { fail phone "$p: no top cause line in the text"; continue; }
  sed -n '/^cause /,/^top cause/p' "$O/pt-$p.out" | awk 'NR > 1 && $2 ~ /%$/ {sub("%", "", $2); print $1, $2}' >"$O/pt-$p.shares"
  python3 -I -c '
import json, sys
p, top, shares = sys.argv[1:4]
d = json.load(open(p))
assert d["top_cause"] == top, (d["top_cause"], top)
text = dict(l.split() for l in open(shares))
c = d["causes"]
assert {x["name"] for x in c} == set(text), (sorted(x["name"] for x in c), sorted(text))
for x in c:
    assert abs(x["share"] - int(text[x["name"]])) < 1, x
assert abs(sum(x["share"] for x in c) - 100) <= len(c), sum(x["share"] for x in c)
assert d["kernel_us"] > 0 and d["busy_cycles"] > 0 and d["advice"] and all("cycles_per_us" in x for x in c)
' "$O/pj-$p.out" "$top" "$O/pt-$p.shares" >"$O/py.err" 2>&1 || fail phone "$p JSON against the text: $(tail -n 1 "$O/py.err" | cut -c1-100)"
done
py j-pdiff '
a=[x for x in d["causes"] if x["name"]=="alu"][0]
assert int(a["share"]["old"])==64 and int(a["share"]["new"])==19, a
assert d["kernel_us"]["old"]>0 and d["kernel_us"]["new"]>0 and d["busy_cycles"]["old"]>0' || fail phone "phone-diff --json alu share is not 64 -> 19: $(tail -n 1 "$O/py.err" | cut -c1-100)"
py j-pbudget 'assert d["verdict"]=="ok" and d["rules"]' || fail phone "phone-budget --json verdict"
printf 'us 3800\ncause alu 57\n' >"$O/p.budget"
run j-pbudget-over phone-budget fixtures/oneplus-alu "$O/p.budget" --json
{ [ "$(rc j-pbudget-over)" = 1 ] && py j-pbudget-over 'assert d["verdict"]=="over" and sum(1 for x in d["rules"] if x["over"])==2'; } || fail phone "phone-budget --json of two broken rules: exit $(rc j-pbudget-over)"

# 7. the text outputs did not move
run t-phone phone fixtures/oneplus-alu; cmp -s "$O/t-phone.out" $G/phone.txt || fail text "phone text differs from $G/phone.txt"
run t-pdiff phone-diff fixtures/oneplus-alu fixtures/oneplus-stream; cmp -s "$O/t-pdiff.out" $G/phone-diff.txt || fail text "phone-diff text differs from $G/phone-diff.txt"
run t-pbud phone-budget fixtures/oneplus-alu fixtures/oneplus-alu/kernel.budget; cmp -s "$O/t-pbud.out" $G/phone-budget.txt || fail text "phone-budget text differs from $G/phone-budget.txt"
run t-pover phone-budget fixtures/oneplus-alu "$O/p.budget"; cmp -s "$O/t-pover.out" $G/phone-budget-over.txt || fail text "phone-budget OVER text differs from $G/phone-budget-over.txt"
run t-app app fixtures/app
n=$(wc -l <$G/app.txt)
head -n "$n" "$O/t-app.out" >"$O/t-app.head"; cmp -s "$O/t-app.head" $G/app.txt || fail text "the app table differs from $G/app.txt"
has t-app "no wave on the traced CU" || fail app "the app list does not explain the dispatch with no wave"
has t-app "1 of 2 dispatches had no wave on the traced CU" || fail app "the empty-dispatch line does not count 1 of 2"
run t-app1 app fixtures/app --top 1
[ "$(grep -c '^saxpy ' "$O/t-app1.out" || true)" = 1 ] && [ "$(grep -c '^__amd' "$O/t-app1.out" || true)" = 0 ] || fail app "app --top 1 does not keep the costliest dispatch only"

# 8. rank: names cut to the width, --wide and --json keep them
run t-rank rank fixtures/rank
[ -z "$(awk 'length > 200' "$O/t-rank.out")" ] || fail rank "a line of the rank table is longer than 200 characters"
long=$(python3 -I -c 'import csv; print(max((x["Kernel_Name"] for x in csv.DictReader(open("fixtures/rank/1_kernel_trace.csv"))), key=len))')
run t-rankw rank fixtures/rank --wide
has t-rankw "$long" || fail rank "--wide does not print the full name"
run t-rank2 rank fixtures/rank --top 2; [ "$(wc -l <"$O/t-rank2.out")" = 5 ] || fail rank "--top 2 is not 5 lines"
COLUMNS=80 run t-rank80 rank fixtures/rank
[ -z "$(awk 'length > 80' "$O/t-rank80.out")" ] || fail rank "COLUMNS=80 does not cut the rank table to 80 columns"

[ "$bad" = 0 ] || exit 1
echo "ok cli: unknown flags, missing values and bad numbers fail with FAIL args, input errors with FAIL input, every output has JSON, the phone and app text did not move"

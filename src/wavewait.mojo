# wavewait table|diff|app|budget|rank DIR: per-instruction issue cost from raw RDNA3 SQTT.
# DIR comes from tools/from-att.sh (a rocprofv3 --att run):
# blob_N.bin (raw SQTT per shader engine) and pcmap.tsv (pc, size, dword, text).
# The decoder is a nibble state machine, tables generated into sqtt_table.mojo.
# One walk of the trace fills the row record (src/row.mojo); every output reads it:
# table (default), --causes, --json, --by-line, --html, diff, app, budget.
from std.collections import Dict, List
from std.os import stat
from std.os.path import exists, isdir
from std.sys import argv, exit
from row import XL, Analysis, Row, fmt1, fmt1x10, jstr, lpad, pad, pcs_of, sgn10, tenths, xcyc
from trace import TL_CAP, analyze, occupancy
from app import AppRow, app_empty, app_list, app_one, app_order, app_pick, print_app, refuse
from diff import diff_json, diff_rows
from rank import print_rank, rank_report
from phone import phone_main
from hints import print_hints
from classes import json_classes, print_classes
from html import write_html
from loops import print_loops
from lines import LineMap, load_dwarf, print_by_line
from json import RuleResult, app_json, budget_json, exposed_order, occ_json, rank_json, table_json
from std.ffi import external_call


def print_table(ref an: Analysis, top: Int, causes: Bool, cut: Bool = False) raises:
    """The table of the retired Python analyzer, byte for byte (fixtures/golden). `cut`: only the `top` costliest rows
    by charged cycles, costliest first, then the cause summary (the ranking below the table would repeat them)."""
    var by_pc = List[Int]()
    for r in an.rows:
        by_pc.append(r.pc)
    sort(by_pc)
    if cut:  # costliest first by the total of the column shown, ties in pc order: one packed key per row, sorted once
        var keys = List[Int]()
        for i in range(len(by_pc)):
            keys.append(cost_of(an, by_pc[i], causes) * 4194304 + (4194303 - i))
        sort(keys)
        var ranked = List[Int]()
        for i in range(len(keys) - 1, -1, -1):
            ranked.append(by_pc[4194303 - keys[i] % 4194304])
        by_pc = ranked^
    print("    pc    avg   max   n  " + ("cause         " if causes else "") + "instruction")
    for k in range(min(top, len(by_pc)) if cut else len(by_pc)):
        var a = by_pc[k]
        var r = an.rows[an.row_of(a)]
        var s = r.sum if not causes else r.csum
        var m = r.mx if not causes else r.cmx
        var row = pad(hex(a), 6) + " " + pad(fmt1(s, r.waves), 6) + " " + pad(String(m), 5) + " " + pad(String(r.waves), 3) + "  "
        if causes:
            row += r.cause + " " * (14 - r.cause.byte_length())
        print(row + r.text)
    if cut and top < len(by_pc):
        print("(" + String(top) + " of " + String(len(by_pc)) + " rows, by " + ("charged " if causes else "") + "cycles; --top 0 prints all)")
    if an.mismatches:
        print("WARN", an.mismatches, "packets matched no instruction class (alignment suspect)")
        if an.first_mismatch != "":
            print("WARN first: " + an.first_mismatch)
    if an.open_waves:
        print("WARN", an.open_waves, "of", an.waves, "waves never ended: the trace stops early (ATT buffer full?), the totals cover only what it holds")
    if not cut:
        # stable insertion sort by average, descending: ties keep first-seen order
        var ranked = List[Row]()
        for r in an.rows:
            ranked.append(r)
        for i in range(1, len(ranked)):
            var j = i
            while j > 0 and ranked[j].sum * ranked[j - 1].waves > ranked[j - 1].sum * ranked[j].waves:
                var t = ranked[j]
                ranked[j] = ranked[j - 1]
                ranked[j - 1] = t
                j -= 1
        print("\ntop", top, "by average delta:")
        for i in range(min(top, len(ranked))):
            var r = ranked[i]
            print(pad(hex(r.pc), 6), pad(fmt1(r.sum, r.waves), 6), "", r.text)
    if causes:
        print("\ncycles by cause (all traced waves):")
        var keys = List[String]()
        for k in an.by_cause.keys():
            keys.append(k)
        for i in range(1, len(keys)):  # largest first
            var j = i
            while j > 0 and an.by_cause[keys[j]] > an.by_cause[keys[j - 1]]:
                keys.swap_elements(j, j - 1)
                j -= 1
        for k in keys:
            print(pad(String(an.by_cause[k]), 8), pad(String(an.by_cause[k] * 100 // an.grand), 3) + "%", "", k)
        if len(an.by_fn) > 1:  # the walk left the kernel: a call of a non-inlined function (s_swappc_b64, s_call_b64)
            print("\ncycles by function:")
            for it in an.by_fn.items():
                print(pad(String(it.value), 8), pad(String(it.value * 100 // an.grand), 3) + "%", "", it.key)

def print_exposed(ref an: Analysis, top: Int) raises:
    """The rows by exposed cycles: what each instruction cost the SIMD once the cycles another wave issued in are
    hidden and a wait several waves sat in together is counted once. top 0 prints all."""
    var order = exposed_order(an, top)
    print("    pc  charged  exposed  overlap  n  cause         instruction")
    for j in order:
        ref r = an.rows[j]
        var x = xcyc(r.xsum)
        print(pad(hex(r.pc), 6) + " " + pad(String(r.csum), 8) + " " + pad(String(x), 8) + " " + pad(String((r.csum - x) * 100 // max(r.csum, 1)), 6) + "% " + pad(String(r.waves), 3) + "  " + lpad(r.cause, 14) + r.text)
    var occ = "occupancy: mean " + fmt1(an.occ, max(an.span, 1)) + ", max " + String(an.occ_max) + " waves on the traced SIMD"
    if an.codeobj != "":
        for k in occupancy(an.codeobj):
            if k[0] == an.kernel:
                occ += "; the code object allows " + String(k[1]) + " (limited by " + k[2] + ")"
    print(occ)
    var x = xcyc(an.xgrand)
    print("exposed " + String(x) + " of " + String(an.grand) + " charged cycles (" + String((an.grand - x) * 100 // max(an.grand, 1)) + "% overlapped: other waves issued or waited in the same cycles); SIMD idle " + String(an.idle) + " of " + String(an.span) + " cycles, " + String(xcyc(an.xtail)) + " after the waves' last traced issue")


def print_energy(ref an: Analysis, args: List[String]) raises:
    """Mining view of --exposed: with --watts W (board power sampled during the run) and --mhs M (the run's
    rate), the W share spent while the traced SIMD issued nothing, and joules per MH. A share of W, not a measured
    split: an idle SIMD still draws clock and leakage power, so the line is an upper bound on what better issue
    density can win."""
    var w = Float64(atof(opt(args, "--watts", "0")))
    if w <= 0:
        return
    var idle = Float64(an.idle) / Float64(max(an.span, 1))
    var line = "energy: " + String(Int(w)) + " W board; SIMD issue-idle " + String(Float64(Int(idle * 1000)) / 10.0) + "% of cycles = up to " + String(Int(w * idle)) + " W with no issue"
    var m = Float64(atof(opt(args, "--mhs", "0")))
    if m > 0:
        line += "; " + String(Float64(Int(w / m * 1000)) / 1000.0) + " J/MH now, " + String(Float64(Int(w / (m / max(1 - idle, 0.01)) * 1000)) / 1000.0) + " J/MH if every idle cycle issued at the same W"
    print(line)


def cost_of(ref an: Analysis, pc: Int, causes: Bool) -> Int:
    """The total cycles of the row at pc, in the column the table shows."""
    ref r = an.rows[an.row_of(pc)]
    return r.csum if causes else r.sum


def diff_main(args: List[String]) raises:
    """The aligned diff of two captures (wavewait diff A B). A and B are capture dirs, or rocprofv3 ATT run dirs when
    --kernel PREFIX / --dispatch N picks one dispatch on each side (the same selector for both). --top N shows the N rows
    that moved the most cycles (a run-dir diff defaults to 20, --top 0 prints all); --by-class adds the class table."""
    if len(args) < 4:
        print("usage: wavewait diff A B [--kernel PREFIX | --dispatch N] [--top N] [--by-class] [--json]")
        exit(1)
    var kernel = opt(args, "--kernel", "")
    var disp = opt(args, "--dispatch", "")
    var run = kernel != "" or disp != ""
    var a: Analysis
    var b: Analysis
    if run:
        var n = atol(disp, 10) if disp != "" else -1
        a = app_pick(args[2], n, kernel, 0, False)
        b = app_pick(args[3], n, kernel, 0, False)
    else:
        check_capture(args[2])
        check_capture(args[3])
        a = analyze(args[2], 0)
        b = analyze(args[3], 0)
    refuse(a, args)
    refuse(b, args)
    var top = atol(opt(args, "--top", "10"), 10) if flag(args, "--top") else (20 if run else 0)
    if flag(args, "--json"):
        diff_json(a, b, top)
    else:
        diff_rows(a, b, top, flag(args, "--by-class"))

def budget_main(args: List[String]) raises:
    """Budget gate (wavewait budget FILE DIR): exit 1 on any rule the capture breaks. FILE lines: `cycles N` (max total), `exposed N`
    or `cause NAME PCT` (max share of one cause, NAME may hold spaces); `#` starts a comment. --json prints every rule and the verdict."""
    if not exists(args[2]):
        die("FAIL input: no budget file " + args[2])
    check_capture(args[3])
    var an = analyze(args[3], 0)
    refuse(an, args)
    var rules = List[RuleResult]()
    for raw in open(args[2], "r").read().split("\n"):
        var line = String(raw.split("#")[0].strip())
        if line == "":
            continue
        var f = line.split()
        var limit = 0
        try:
            limit = atol(String(f[len(f) - 1]))
        except:
            raise Error("budget: no number at the end of rule " + line)
        var have = an.grand
        var rule = String(f[0])
        if rule == "cause":
            var name = String(" ").join(f[1 : len(f) - 1])
            have = an.by_cause.get(String(name), 0) * 100 // max(an.grand, 1)
        elif rule == "exposed":
            have = xcyc(an.xgrand)
        elif rule != "cycles":
            raise Error("budget: unknown rule " + line)
        rules.append(RuleResult(line, limit, have))
    var broken = 0
    for r in rules:
        broken += 1 if r.over else 0
    if flag(args, "--json"):
        print(budget_json(args[2], args[3], rules))
    else:
        for r in rules:
            if r.over:
                print("OVER " + r.rule + " (have " + String(r.have) + ")")
    if broken:
        exit(1)
    if not flag(args, "--json"):
        print("ok budget: " + String(an.grand) + " cycles within " + args[2])


def die(msg: String):
    """A FAIL line and exit 1: the one way a command line or an input error ends."""
    print(msg)
    exit(1)


def check_capture(dir: String):
    """A capture dir holds blob_N.bin and pcmap.tsv; anything else is named before the walk starts."""
    if not isdir(dir):
        die("FAIL input: " + dir + " is not a directory (a capture dir from tools/from-att.sh, or use: wavewait app RUNDIR)")
    if not exists(dir + "/pcmap.tsv"):
        die("FAIL input: no pcmap.tsv in " + dir + " (make it with tools/from-att.sh, or use: wavewait app RUNDIR)")
    if not exists(dir + "/blob_0.bin"):
        die("FAIL input: no blob_0.bin in " + dir + " (make it with tools/from-att.sh)")


def flag(args: List[String], name: String) -> Bool:
    for a in args:
        if a == name:
            return True
    return False


def opt(args: List[String], name: String, dflt: String) -> String:
    for i in range(len(args)):
        if args[i] == name and i + 1 < len(args):
            return args[i + 1]
    return dflt


comptime USAGE = """usage: wavewait [table] DIR [--top N] [--causes] [--by-class [--watts W --tok-s T]] [--by-line] [--hints] [--exposed [--watts W [--mhs M]]]
                         [--loops] [--json] [--html OUT] [--gui] [--allow-mism]
       wavewait app RUNDIR [--top N] [--json]   one row per dispatch of a rocprofv3 ATT run
       wavewait app RUNDIR (--dispatch N | --kernel NAME) [table flags]   one dispatch in full
       wavewait diff A B [--kernel PREFIX | --dispatch N] [--top N] [--by-class] [--json] [--allow-mism]
       wavewait budget FILE DIR [--json]   FILE rules: cycles N, exposed N, cause NAME PCT; exit 1 names each broken rule
       wavewait rank RUNDIR [--top N] [--stages FILE] [--wide] [--json]   every kernel of a rocprofv3 --kernel-trace csv run
       wavewait occ CODEOBJ [--json]  waves per SIMD each kernel allows
       wavewait phone OUT | phone-diff OLD NEW | phone-budget OUT FILE   [--json]   phone GPU captures from scripts/ww-phone
       wavewait sim                   blocked (docs/W7-blocked.md)
DIR is a capture dir from tools/from-att.sh; README.md and docs/api.md have the full table.
A failure is one FAIL line and exit 1 (3: the walk lost alignment, 2: sim)."""

comptime SUBS = " app diff budget rank occ phone phone-diff phone-budget sim table "


def usage_of(kind: String) -> String:
    """The one usage line of a subcommand, printed after a FAIL args line."""
    if kind == "app":
        return "usage: wavewait app RUNDIR [--top N] [--json]  |  wavewait app RUNDIR (--dispatch N | --kernel NAME) [table flags]"
    if kind == "diff":
        return "usage: wavewait diff A B [--kernel PREFIX | --dispatch N] [--top N] [--by-class] [--json] [--allow-mism]"
    if kind == "budget":
        return "usage: wavewait budget FILE DIR [--json] [--allow-mism]"
    if kind == "rank":
        return "usage: wavewait rank RUNDIR [--top N] [--stages FILE] [--wide] [--json]"
    if kind == "occ":
        return "usage: wavewait occ CODEOBJ [--json]"
    if kind == "phone":
        return "usage: wavewait phone OUT [--json]"
    if kind == "phone-diff":
        return "usage: wavewait phone-diff OLD NEW [--json]"
    if kind == "phone-budget":
        return "usage: wavewait phone-budget OUT FILE [--json]"
    if kind == "sim":
        return "usage: wavewait sim"
    return "usage: wavewait [table] DIR [--top N] [--causes] [--by-class] [--by-line] [--hints] [--exposed] [--loops] [--json] [--html OUT] [--allow-mism]  (wavewait --help lists every flag)"


struct Spec(Copyable):
    var need: Int  # positional arguments
    var names: String  # their names, space apart
    var vals: String  # flags that take a value
    var ints: String  # the value flags that want a whole number
    var nums: String  # the value flags that want a number
    var bools: String

    def __init__(out self, need: Int, names: String, vals: String, ints: String, nums: String, bools: String):
        self.need = need
        self.names = names
        self.vals = vals
        self.ints = ints
        self.nums = nums
        self.bools = bools


comptime TABLE_VALS = " --top --html --watts --mhs --tok-s "
comptime TABLE_BOOLS = " --causes --by-class --by-line --hints --exposed --loops --json --gui --allow-mism "


def spec_of(kind: String, select: Bool) -> Spec:
    if kind == "table":
        return Spec(1, "DIR", TABLE_VALS, " --top ", " --watts --mhs --tok-s ", TABLE_BOOLS)
    if kind == "app" and select:
        return Spec(1, "RUNDIR", String(TABLE_VALS) + "--dispatch --kernel ", " --top --dispatch ", " --watts --mhs --tok-s ", TABLE_BOOLS)
    if kind == "app":
        return Spec(1, "RUNDIR", " --top ", " --top ", "  ", " --json --allow-mism ")
    if kind == "diff":
        return Spec(2, "A B", " --kernel --dispatch --top ", " --dispatch --top ", "  ", " --by-class --json --allow-mism ")
    if kind == "budget":
        return Spec(2, "FILE DIR", "  ", "  ", "  ", " --json --allow-mism ")
    if kind == "rank":
        return Spec(1, "RUNDIR", " --top --stages ", " --top ", "  ", " --wide --json ")
    if kind == "occ":
        return Spec(1, "CODEOBJ", "  ", "  ", "  ", " --json ")
    if kind == "phone":
        return Spec(1, "OUT", "  ", "  ", "  ", " --json ")
    if kind == "phone-diff":
        return Spec(2, "OLD NEW", "  ", "  ", "  ", " --json ")
    if kind == "phone-budget":
        return Spec(2, "OUT FILE", "  ", "  ", "  ", " --json ")
    return Spec(0, "", "  ", "  ", "  ", "  ")


def listed(words: String, w: String) -> Bool:
    return words.find(" " + w + " ") >= 0


def is_number(s: String, dot: Bool) -> Bool:
    """Digits only, or with `dot` one decimal point inside them."""
    var digits = 0
    var dots = 0
    for c in s.as_bytes():
        if Int(c) >= 48 and Int(c) <= 57:
            digits += 1
        elif dot and Int(c) == 46 and dots == 0:
            dots += 1
        else:
            return False
    return digits > 0


def bad_args(msg: String, kind: String):
    die("FAIL args: " + msg + "\n" + usage_of(kind))


def parse_args(args: List[String]) -> List[String]:
    """The one argument parser: a table of the flags each command knows, with or without a value. Anything else is
    `FAIL args: ...` and the usage line, exit 1. Returns [program, command, positionals..., flags...] so the commands
    read their arguments by position whatever the order on the command line was; a capture dir alone is `table DIR`."""
    var first = String(args[1])
    var sub = listed(String(SUBS), first)
    var kind = first if sub else String("table")
    var select = kind == "app" and (flag(args, "--dispatch") or flag(args, "--kernel"))
    var sp = spec_of(kind, select)
    var pos = List[String]()
    var opts = List[String]()
    var outs = List[String]()
    var i = 2 if sub else 1
    while i < len(args):
        var a = String(args[i])
        if a.startswith("-") and a.byte_length() > 1:
            if listed(sp.vals, a):
                if i + 1 >= len(args) or String(args[i + 1]).startswith("--"):
                    bad_args(a + " needs a value", kind)
                var v = String(args[i + 1])
                if listed(sp.ints, a) and not is_number(v, False):
                    bad_args(a + " wants a whole number, got '" + v + "'", kind)
                if listed(sp.nums, a) and not is_number(v, True):
                    bad_args(a + " wants a number, got '" + v + "'", kind)
                opts.append(a)
                opts.append(v)
                if a == "--html":
                    outs.append(a)
                i += 2
                continue
            if not listed(sp.bools, a):
                bad_args("unknown flag " + a, kind)
            opts.append(a)
            if a == "--exposed" or a == "--loops" or a == "--hints" or a == "--by-class" or a == "--by-line" or a == "--json":
                outs.append(a)
            i += 1
        else:
            pos.append(a)
            i += 1
    if len(pos) < sp.need:
        bad_args("missing " + String(" ").join(sp.names.split(" ")[len(pos) :]), kind)
    if len(pos) > sp.need:
        bad_args("unexpected argument " + pos[sp.need], kind)
    if len(outs) > 1 and (kind == "table" or select):
        var two = List[String]()  # --json only clashes with --html: it is the JSON form of any other output
        for o in outs:
            if o != "--json" or "--html" in outs:
                two.append(o)
        if len(two) > 1:
            bad_args(two[0] + " and " + two[1] + " are two outputs, give one", kind)
    var out = List[String]()
    out.append(String(args[0]))
    out.append(kind)
    for p in pos:
        out.append(p)
    for o in opts:
        out.append(o)
    return out^


def main():
    try:
        run()
    except e:
        print("FAIL " + String(e))
        exit(1)


def run() raises:
    var orig = List[String]()
    for a in argv():
        orig.append(String(a))
    if len(orig) < 2:
        print(USAGE)
        exit(1)
    if orig[1] == "-h" or orig[1] == "--help" or orig[1] == "help":
        print(USAGE)
        return
    var args = parse_args(orig)
    if flag(args, "--gui"):
        gui_handoff(orig)
        return
    var cmd = args[1]
    if cmd == "diff":
        diff_main(args)
    elif cmd == "phone" or cmd == "phone-diff" or cmd == "phone-budget":  # Adreno captures from scripts/ww-phone (src/phone.mojo)
        phone_main(args)
    elif cmd == "occ":  # wavewait occ CODEOBJ: the waves per SIMD each kernel allows, and the limit
        occ_main(args)
    elif cmd == "app" and opt(args, "--dispatch", "") == "" and opt(args, "--kernel", "") == "":
        app_list_main(args)
    elif cmd == "app":
        var an_a = capture(args)
        emit(an_a, args, True)
    elif cmd == "budget":
        budget_main(args)
    elif cmd == "rank":
        rank_main(args)
    elif cmd == "sim":
        print("sim: blocked, the per-SIMD scheduler does not exist yet (docs/W7-blocked.md)")
        exit(2)
    else:
        var an = capture(args)
        emit(an, args, False)


def occ_main(args: List[String]) raises:
    """wavewait occ CODEOBJ [--json]: the waves per SIMD each kernel of a code object allows, and the limit."""
    if not exists(args[2]):
        die("FAIL input: no code object " + args[2])
    if not exists("/usr/bin/llvm-readelf"):
        die("FAIL input: /usr/bin/llvm-readelf is missing (the system LLVM reads the kernel notes)")
    var ks = occupancy(args[2])
    if not len(ks):
        die("FAIL input: no kernel in " + args[2] + " (a gfx1100 code object holds kernel notes)")
    if flag(args, "--json"):
        print(occ_json(ks))
        return
    for k in ks:
        print(String(k[1]) + " " + k[2] + " " + k[0])


def app_list_main(args: List[String]) raises:
    """wavewait app RUNDIR [--top N] [--json]: one row per dispatch; exit 3 when a walk lost alignment."""
    var rows = app_list(args[2])
    var order = app_order(rows, atol(opt(args, "--top", "-1"), 10))
    if flag(args, "--json"):
        print(app_json(args[2], rows, order))
    else:
        print_app(rows, order)
    var bad = 0
    for r in rows:
        bad += 1 if r.mism else 0
    if bad and "--allow-mism" not in args:
        if not flag(args, "--json"):
            print("FAIL walk:", bad, "dispatches with mism > 0: their rows are not trusted (--allow-mism accepts them)")
        exit(3)


def rank_main(args: List[String]) raises:
    """wavewait rank RUNDIR [--top N] [--stages FILE] [--wide] [--json]: kernels by summed time, costliest first, and the GPU's idle share."""
    var stages = opt(args, "--stages", "")
    if stages != "" and not exists(stages):
        die("FAIL input: no stage file " + stages)
    var rep = rank_report(args[2], stages)
    var top = atol(opt(args, "--top", "20"), 10)
    if flag(args, "--json"):
        print(rank_json(rep, top))
    else:
        print_rank(rep, top, flag(args, "--wide"))


def capture(args: List[String]) raises -> Analysis:
    """The one capture a command line names: an app dispatch (app --dispatch/--kernel) or a capture dir."""
    var tl = TL_CAP if opt(args, "--html", "") != "" else 0
    # the source positions only cost a dwarfdump child when the output shows them
    var want_lines = flag(args, "--by-line") or flag(args, "--json")
    if args[1] == "app":
        return app_one(args, tl, want_lines)
    var dir = String(args[2]) if args[1] == "table" else String(args[1])
    check_capture(dir)
    return analyze(dir, tl, dir + "/codeobj.out" if want_lines else "")


def gui_handoff(args: List[String]) raises:
    """--gui: the same command line in wavewait-gui (src/gui.mojo, imkit), built only when mojo-imkit is next to the repo."""
    var bin = args[0] + "-gui"
    # one buffer holds every argument, the pointers are taken once it stops growing (std Process.run's argv dangles)
    var data = List[UInt8]()
    var offs = List[Int]()
    for i in range(len(args)):
        offs.append(len(data))
        data.extend((bin if i == 0 else args[i]).as_bytes())
        data.append(0)
    var ptrs = List[Int]()
    for o in offs:
        ptrs.append(Int(data.unsafe_ptr()) + o)
    ptrs.append(0)
    _ = external_call["execvp", Int32](Int(data.unsafe_ptr()), Int(ptrs.unsafe_ptr()))
    _ = data^  # the Int addresses do not keep the buffers alive: hold them past the call
    _ = ptrs^
    print("--gui: cannot start " + bin + " (check.sh builds it when ../mojo-libs/libs/imkit exists)")
    exit(2)


def emit(ref an: Analysis, args: List[String], app: Bool) raises:
    """The output the flags ask for, from one analysed capture (a capture dir or one app dispatch)."""
    refuse(an, args)
    var top = 10
    if flag(args, "--top"):
        top = atol(opt(args, "--top", "10"), 10)
    var causes = flag(args, "--causes")
    var html = opt(args, "--html", "")
    if html != "":
        write_html(an, html)
    elif flag(args, "--json"):
        var view = String("")  # the view the flags name adds its key to the one table object
        if flag(args, "--exposed"):
            view = "exposed"
        elif flag(args, "--loops"):
            view = "loops"
        elif flag(args, "--hints"):
            view = "hints"
        elif flag(args, "--by-line"):
            view = "lines"
        print(table_json(an, view, top if flag(args, "--top") else 0))
    elif flag(args, "--exposed"):
        print_exposed(an, top)
        print_energy(an, args)
    elif flag(args, "--loops"):
        print_loops(an, top)
    elif flag(args, "--hints"):
        print_hints(an)
    elif flag(args, "--by-class"):
        print_classes(an, Float64(atof(opt(args, "--watts", "0"))), Float64(atof(opt(args, "--tok-s", "0"))))
    elif flag(args, "--by-line"):
        print_by_line(an)
    else:
        # --top N cuts the table of an app dispatch and every --causes table; the plain capture table stays whole
        # (its golden, and --top 0 meaning "all rows", predate the cut)
        print_table(an, top, causes, flag(args, "--top") and top > 0 and (app or causes))

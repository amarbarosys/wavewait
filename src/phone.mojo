# wavewait phone OUT | phone-diff OLD NEW | phone-budget OUT FILE: cause table of Adreno captures from scripts/ww-phone.
# OUT/counters.tsv (wwk: group countable pass idle run), OUT/list (id countable GROUP:NAME), OUT/run.txt (time_us).
# Cycle counters of the shader processor map to causes through assets/adreno-causes.tsv (suffix, cause, action);
# a cause's share is its cycles over the sum of all mapped cycles. Deltas are run minus idle window, clamped at 0.
# phone-diff: kernel time and per-cause cycles of NEW against OLD (same device, kernel N and MB assumed).
from std.collections import Dict, List
from std.sys import exit
from std.os.path import exists
from row import lpad, pad

comptime CAUSES = "assets/adreno-causes.tsv"  # default; a capture with OUT/causes.tsv (Mali: assets/mali-causes.tsv) uses its own


def causes_file(d: String) -> String:
    return d + "/causes.tsv" if exists(d + "/causes.tsv") else String(CAUSES)


def rows(path: String) raises -> List[List[String]]:
    var out = List[List[String]]()
    for ln in open(path, "r").read().split("\n"):
        var s = String(ln)
        if s.byte_length() > 0:
            var f = List[String]()
            for x in s.split("\t" if s.find("\t") >= 0 else " "):
                f.append(String(x))
            out.append(f^)
    return out^


def kernel_us(d: String) raises -> Float64:
    for r in rows(d + "/run.txt"):
        if r[0] == "time_us":
            return atof(r[1])
    return 1.0


def causes_of(d: String, mut act: Dict[String, String], mut order: List[String]) raises -> Dict[String, Float64]:
    """Cycles per us of each cause in capture d; fills act (cause -> action) and order (table order)."""
    var name = Dict[String, String]()
    for r in rows(d + "/list"):
        name[r[0] + ":" + r[1]] = r[2]
    var us = kernel_us(d)
    var val = Dict[String, Float64]()
    for r in rows(d + "/counters.tsv"):
        var k = r[0] + ":" + r[1]
        if k in name:
            val[name[k]] = val.get(name[k], 0.0) + max(Float64(atol(r[4]) - atol(r[3])), 0.0) / us
    var cyc = Dict[String, Float64]()
    for c in rows(causes_file(d)):
        if c[1] not in act:
            act[c[1]] = c[2]
            order.append(c[1])
        for e in val.items():
            if e.key.endswith(c[0]) and e.key.find("BV_") < 0:
                cyc[c[1]] = cyc.get(c[1], 0.0) + e.value
    return cyc^


def busy_cycles(d: String) raises -> Float64:
    """Clock-free kernel cost: Adreno SP_BUSY_CYCLES or Mali GPU active cycles delta (run minus idle)."""
    var name = Dict[String, String]()
    for r in rows(d + "/list"):
        name[r[0] + ":" + r[1]] = r[2]
    var c = 0.0
    for r in rows(d + "/counters.tsv"):
        var k = r[0] + ":" + r[1]
        if k in name and (name[k].endswith("SP_BUSY_CYCLES") or name[k] == "GPU active cycles") and name[k].find("BV_") < 0:
            c += max(Float64(atol(r[4]) - atol(r[3])), 0.0)
    return c


def run_line(d: String, key: String) raises -> String:
    for r in rows(d + "/run.txt"):
        if r[0] == key and len(r) > 1:
            return r[1]
    return ""


def total(cyc: Dict[String, Float64]) -> Float64:
    var t = 0.0
    for e in cyc.items():
        t += e.value
    return t


def phone_main(args: List[String]) raises:
    if len(args) < 3:
        print("usage: wavewait phone OUT  |  wavewait phone-diff OLD NEW")
        exit(1)
    for i in range(2, min(len(args), 4)):
        if args[1] != "phone-budget" or i == 2:
            if not exists(args[i] + "/counters.tsv"):
                print("FAIL phone: no capture at", args[i], "(counters.tsv missing)")
                exit(1)
    var act = Dict[String, String]()
    var order = List[String]()
    var a = causes_of(args[2], act, order)
    var ta = total(a)
    if ta == 0.0:
        print("FAIL phone: no shader cycle counter moved in", args[2])
        exit(1)
    if args[1] == "phone-budget":  # FILE lines: "us N [+P%]" (window max, P = clock-drift margin) or "cause NAME P"
        var bad = 0
        for r in rows(args[3]):
            if r[0] == "us" or r[0] == "cycles":
                var lim = atof(r[1]) * (1.0 + (atof(r[2].strip("+%")) / 100 if len(r) > 2 else 0.0))
                var have = kernel_us(args[2]) if r[0] == "us" else busy_cycles(args[2])
                if have > lim:
                    print("OVER", r[0], Int(lim), "(have", Int(have), ")")
                    bad += 1
            elif r[0] == "cause" and a.get(r[1], 0.0) * 100 / ta > atof(r[2]):
                print("OVER cause", r[1], r[2] + "%", "(have", String(Int(a.get(r[1], 0.0) * 100 / ta)) + "%)")
                bad += 1
        if bad:
            exit(1)
        print("ok budget", args[3])
        return
    if args[1] == "phone-diff":
        if len(args) < 4:
            print("usage: wavewait phone-diff OLD NEW")
            exit(1)
        var b = causes_of(args[3], act, order)
        var tb = total(b)
        var ua = kernel_us(args[2])
        var ub = kernel_us(args[3])
        print("kernel window", Int(ua), "->", Int(ub), "us (" + String(Int((ub - ua) * 100 / ua)) + "%)")
        var ca = busy_cycles(args[2])
        var cb = busy_cycles(args[3])
        print("busy cycles", Int(ca), "->", Int(cb), "(" + String(Int((cb - ca) * 100 / max(ca, 1.0))) + "%)")
        print("cause    old%   new%   cycles/us old -> new")
        for c in order:
            var x = a.get(c, 0.0)
            var y = b.get(c, 0.0)
            print(lpad(c, 8), pad(String(Int(x * 100 / ta)) + "%", 6), pad(String(Int(y * 100 / max(tb, 1.0))) + "%", 6), pad(String(Int(x)), 9), "->", Int(y))
        return
    print("wavewait phone", args[2], " kernel window", Int(kernel_us(args[2])), "us,", Int(busy_cycles(args[2])), "busy cycles")
    if run_line(args[2], "listing"):
        print("listing:", run_line(args[2], "listing"), "->", args[2] + "/listing.s")
    print("cause    share  cycles/us")
    var top = String("")
    var best = -1.0
    for c in order:
        var v = a.get(c, 0.0)
        print(lpad(c, 8), pad(String(Int(v * 100 / ta)) + "%", 6), pad(String(Int(v)), 9))
        if v > best:
            best = v
            top = c
    print("top cause:", top, "->", act[top])

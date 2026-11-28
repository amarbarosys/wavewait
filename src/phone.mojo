# wavewait phone OUT | phone-diff OLD NEW | phone-budget OUT FILE: cause table of Adreno captures from scripts/ww-phone.
# OUT/counters.tsv (wwk: group countable pass idle run), OUT/list (id countable GROUP:NAME), OUT/run.txt (time_us).
# Cycle counters of the shader processor map to causes through assets/adreno-causes.tsv (suffix, cause, action);
# a cause's share is its cycles over the sum of all mapped cycles. Deltas are run minus idle window, clamped at 0.
# phone-diff: kernel time and per-cause cycles of NEW against OLD (same device, kernel N and MB assumed).
from std.collections import Dict, List
from std.sys import exit
from std.os.path import exists
from row import jstr, lpad, pad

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


def f1(v: Float64) -> String:
    """A share or a rate with one decimal, cut (not rounded), so its whole part is the percent the text table prints."""
    return String(Float64(Int(v * 10)) / 10.0)


struct Rule(Copyable):
    var text: String  # the budget line
    var limit: Int
    var have: Int
    var over: Bool
    var line: String  # the OVER line the text mode prints

    def __init__(out self, text: String, limit: Int, have: Int, over: Bool, line: String):
        self.text = text
        self.limit = limit
        self.have = have
        self.over = over
        self.line = line


def budget_rules(out_dir: String, file: String, ref a: Dict[String, Float64], ta: Float64) raises -> List[Rule]:
    """Every rule of a phone budget FILE against the capture: us N [+P%], cycles N [+P%], cause NAME P."""
    var out = List[Rule]()
    for r in rows(file):
        var text = String(" ").join(r)
        if r[0] == "us" or r[0] == "cycles":
            var lim = atof(r[1]) * (1.0 + (atof(r[2].strip("+%")) / 100 if len(r) > 2 else 0.0))
            var have = kernel_us(out_dir) if r[0] == "us" else busy_cycles(out_dir)
            out.append(Rule(text, Int(lim), Int(have), have > lim, "OVER " + r[0] + " " + String(Int(lim)) + " (have " + String(Int(have)) + " )"))
        elif r[0] == "cause":
            var have = a.get(r[1], 0.0) * 100 / ta
            out.append(Rule(text, Int(atof(r[2])), Int(have), have > atof(r[2]), "OVER cause " + r[1] + " " + r[2] + "% (have " + String(Int(have)) + "%)"))
    return out^


def phone_main(args: List[String]) raises:
    var cmd = args[1]
    var nd = 2 if cmd == "phone-diff" else 1  # capture dirs among the arguments
    if len(args) < 2 + nd or (cmd == "phone-budget" and len(args) < 4):
        print("usage: wavewait phone OUT  |  wavewait phone-diff OLD NEW  |  wavewait phone-budget OUT FILE")
        exit(1)
    var js = "--json" in args
    for i in range(2, 2 + nd):
        if not exists(args[i] + "/counters.tsv"):
            print("FAIL phone: no capture at", args[i], "(counters.tsv missing)")
            exit(1)
    if cmd == "phone-budget" and not exists(args[3]):
        print("FAIL input: no budget file " + args[3])
        exit(1)
    var act = Dict[String, String]()
    var order = List[String]()
    var a = causes_of(args[2], act, order)
    var ta = total(a)
    if ta == 0.0:
        print("FAIL phone: no shader cycle counter moved in", args[2])
        exit(1)
    if cmd == "phone-budget":  # FILE lines: "us N [+P%]" (window max, P = clock-drift margin) or "cause NAME P"
        var rules = budget_rules(args[2], args[3], a, ta)
        var bad = 0
        for r in rules:
            bad += 1 if r.over else 0
        if js:
            var s = String("{\n  \"schema\": 1,\n  \"capture\": " + jstr(args[2]) + ",\n  \"file\": " + jstr(args[3]) + ",\n  \"rules\": [\n")
            for i in range(len(rules)):
                ref r = rules[i]
                s += "    {\"rule\": " + jstr(r.text) + ", \"limit\": " + String(r.limit) + ", \"have\": " + String(r.have) + ", \"over\": " + ("true" if r.over else "false") + "}" + ("," if i < len(rules) - 1 else "") + "\n"
            s += "  ],\n  \"verdict\": " + ("\"over\"" if bad else "\"ok\"") + "\n}"
            print(s)
        else:
            for r in rules:
                if r.over:
                    print(r.line)
        if bad:
            exit(1)
        if not js:
            print("ok budget", args[3])
        return
    if cmd == "phone-diff":
        var b = causes_of(args[3], act, order)
        var tb = total(b)
        var ua = kernel_us(args[2])
        var ub = kernel_us(args[3])
        var ca = busy_cycles(args[2])
        var cb = busy_cycles(args[3])
        if js:
            var s = String("{\n  \"schema\": 1,\n  \"old\": " + jstr(args[2]) + ",\n  \"new\": " + jstr(args[3]) + ",\n")
            s += "  \"kernel_us\": {\"old\": " + String(Int(ua)) + ", \"new\": " + String(Int(ub)) + "},\n"
            s += "  \"busy_cycles\": {\"old\": " + String(Int(ca)) + ", \"new\": " + String(Int(cb)) + "},\n  \"causes\": [\n"
            for i in range(len(order)):
                var x = a.get(order[i], 0.0)
                var y = b.get(order[i], 0.0)
                s += "    {\"name\": " + jstr(order[i]) + ", \"share\": {\"old\": " + f1(x * 100 / ta) + ", \"new\": " + f1(y * 100 / max(tb, 1.0)) + "}, \"cycles_per_us\": {\"old\": " + String(Int(x)) + ", \"new\": " + String(Int(y)) + "}}" + ("," if i < len(order) - 1 else "") + "\n"
            s += "  ]\n}"
            print(s)
            return
        print("kernel window", Int(ua), "->", Int(ub), "us (" + String(Int((ub - ua) * 100 / ua)) + "%)")
        print("busy cycles", Int(ca), "->", Int(cb), "(" + String(Int((cb - ca) * 100 / max(ca, 1.0))) + "%)")
        print("cause    old%   new%   cycles/us old -> new")
        for c in order:
            var x = a.get(c, 0.0)
            var y = b.get(c, 0.0)
            print(lpad(c, 8), pad(String(Int(x * 100 / ta)) + "%", 6), pad(String(Int(y * 100 / max(tb, 1.0))) + "%", 6), pad(String(Int(x)), 9), "->", Int(y))
        return
    var top = String("")
    var best = -1.0
    for c in order:
        if a.get(c, 0.0) > best:
            best = a.get(c, 0.0)
            top = c
    if js:
        var s = String("{\n  \"schema\": 1,\n  \"capture\": " + jstr(args[2]) + ",\n  \"kernel_us\": " + String(Int(kernel_us(args[2]))) + ",\n  \"busy_cycles\": " + String(Int(busy_cycles(args[2]))) + ",\n  \"causes\": [\n")
        for i in range(len(order)):
            var v = a.get(order[i], 0.0)
            s += "    {\"name\": " + jstr(order[i]) + ", \"share\": " + f1(v * 100 / ta) + ", \"cycles_per_us\": " + String(Int(v)) + "}" + ("," if i < len(order) - 1 else "") + "\n"
        s += "  ],\n  \"top_cause\": " + jstr(top) + ",\n  \"advice\": " + jstr(act[top]) + "\n}"
        print(s)
        return
    print("wavewait phone", args[2], " kernel window", Int(kernel_us(args[2])), "us,", Int(busy_cycles(args[2])), "busy cycles")
    if run_line(args[2], "listing"):
        print("listing:", run_line(args[2], "listing"), "->", args[2] + "/listing.s")
    print("cause    share  cycles/us")
    for c in order:
        var v = a.get(c, 0.0)
        print(lpad(c, 8), pad(String(Int(v * 100 / ta)) + "%", 6), pad(String(Int(v)), 9))
    print("top cause:", top, "->", act[top])

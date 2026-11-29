# The JSON of every output: each is built as one String from the data functions of its printer
# (hints, loops, lines, rank, app), so a script gets the same numbers the text shows. Strings go through row.jstr.
from std.collections import List
from app import AppRow, app_empty
from classes import json_classes
from hints import hints
from lines import line_costs
from loops import loop_report
from rank import RankReport, cut_name, stage_top
from row import Analysis, fmt1, fmt1x10, jstr, pcs_of, tenths, xcyc


struct RuleResult(Copyable):
    var rule: String  # the budget line
    var limit: Int
    var have: Int
    var over: Bool

    def __init__(out self, rule: String, limit: Int, have: Int):
        self.rule = rule
        self.limit = limit
        self.have = have
        self.over = have > limit


def causes_by_size(ref an: Analysis) raises -> List[String]:
    """The causes of a capture, the one with the most cycles first."""
    var keys = List[String]()
    for k in an.by_cause.keys():
        keys.append(k)
    for i in range(1, len(keys)):
        var j = i
        while j > 0 and an.by_cause[keys[j]] > an.by_cause[keys[j - 1]]:
            keys.swap_elements(j, j - 1)
            j -= 1
    return keys^


def exposed_order(ref an: Analysis, top: Int) -> List[Int]:
    """The row indexes by exposed cycles, the most first; top 0 gives all of them."""
    var keys = List[Int]()  # exposed * 2^22 + row index, sorted once
    for i in range(len(an.rows)):
        keys.append(an.rows[i].xsum * 4194304 + i)
    sort(keys)
    var n = len(keys) if top <= 0 else min(top, len(keys))
    var out = List[Int]()
    for j in range(len(keys) - 1, len(keys) - 1 - n, -1):
        out.append(keys[j] % 4194304)
    return out^


def _view_json(ref an: Analysis, view: String, top: Int) raises -> String:
    """The array a view adds to the table object: hints, loops, exposed_rows or lines."""
    var s = String()
    if view == "hints":
        var hs = hints(an)
        s += ",\n  \"hints\": ["
        for i in range(len(hs)):
            ref h = hs[i]
            s += ("\n" if i == 0 else ",\n") + "    {\"pc\": " + String(h.pc) + ", \"rule\": " + jstr(h.rule) + ", \"cycles\": " + fmt1x10(h.cycles) + ", \"penalty\": " + jstr(h.penalty) + ", \"text\": " + jstr(h.text) + "}"
        s += "\n  ]" if len(hs) else "]"
    elif view == "loops":
        var rep = loop_report(an)
        var g = max(an.grand, 1)
        s += ",\n  \"loops\": ["
        var n = len(rep.loops) if top <= 0 else min(top, len(rep.loops))
        for i in range(n):
            ref l = rep.loops[i]
            s += ("\n" if i == 0 else ",\n") + "    {\"lo\": " + String(l.lo) + ", \"hi\": " + String(l.hi) + ", \"cycles\": " + String(l.cycles) + ", \"percent\": " + String(l.cycles * 100 // g) + ", \"insts\": " + String(l.n) + ", \"kind\": " + ("\"spin\"" if l.spin else "\"loop\"") + ", \"top_cause\": " + jstr(l.cause) + "}"
        s += "\n  ]" if n else "]"
        s += ",\n  \"loops_outside\": " + String(rep.outside) + ",\n  \"loops_spin\": " + String(rep.spin_total)
    elif view == "exposed":
        var order = exposed_order(an, top)
        s += ",\n  \"exposed_rows\": ["
        for i in range(len(order)):
            ref r = an.rows[order[i]]
            var x = xcyc(r.xsum)
            s += ("\n" if i == 0 else ",\n") + "    {\"pc\": " + String(r.pc) + ", \"charged\": " + String(r.csum) + ", \"exposed\": " + String(x) + ", \"overlap\": " + String((r.csum - x) * 100 // max(r.csum, 1)) + ", \"cause\": " + jstr(r.cause) + ", \"text\": " + jstr(r.text) + "}"
        s += "\n  ]" if len(order) else "]"
    elif view == "lines":
        var cs = line_costs(an)
        s += ",\n  \"lines\": ["
        for i in range(len(cs)):
            ref c = cs[i]
            s += ("\n" if i == 0 else ",\n") + "    {\"file\": " + jstr(c.file) + ", \"line\": " + String(c.line) + ", \"cycles\": " + String(c.cycles) + ", \"n\": " + String(c.n) + ", \"text\": " + jstr(c.text) + "}"
        s += "\n  ]" if len(cs) else "]"
    return s^


def table_json(ref an: Analysis, view: String = "", top: Int = 0) raises -> String:
    """The rows as JSON: one object per row (pc order), the totals and the capture's identity, stable key order.
    view: "" or hints, loops, exposed, lines: the one more key (hints, loops, exposed_rows, lines) that output adds.
    top limits the loops and exposed rows (0 = all)."""
    var by_pc = pcs_of(an)
    var s = String("{\n")
    s += "  \"dir\": " + jstr(an.dir) + ",\n"
    s += "  \"waves\": " + String(an.waves) + ",\n"
    s += "  \"grand\": " + String(an.grand) + ",\n"
    s += "  \"exposed\": " + String(xcyc(an.xgrand)) + ", \"idle\": " + String(an.idle) + ", \"tail\": " + String(xcyc(an.xtail)) + ", \"span\": " + String(an.span) + ",\n"
    s += "  \"rows\": [\n"
    for i in range(len(by_pc)):
        ref r = an.rows[an.idx[by_pc[i]]]
        var c = "," if i < len(by_pc) - 1 else ""
        s += "    {\"pc\": " + String(r.pc) + ", \"text\": " + jstr(r.text) + ", \"waves\": " + String(r.waves) + ", \"avg\": " + fmt1x10(tenths(r.sum, r.waves)) + ", \"sum\": " + String(r.sum) + ", \"max\": " + String(r.mx) + ", \"cavg\": " + fmt1x10(tenths(r.csum, r.waves)) + ", \"csum\": " + String(r.csum) + ", \"cmax\": " + String(r.cmx) + ", \"cause\": " + jstr(r.cause) + ", \"file\": " + jstr(r.file) + ", \"line\": " + String(r.line) + ", \"exposed\": " + String(xcyc(r.xsum)) + "}" + c + "\n"
    s += "  ],\n"
    s += "  \"causes\": {\n"
    var keys = causes_by_size(an)
    for i in range(len(keys)):
        s += "    " + jstr(keys[i]) + ": " + String(an.by_cause[keys[i]]) + ("," if i < len(keys) - 1 else "") + "\n"
    s += "  },\n"
    s += json_classes(an) + ",\n"
    s += "  \"schema\": 1,\n"
    s += "  \"kernel\": " + jstr(an.kernel) + ",\n"
    s += "  \"mism\": " + String(an.mismatches) + ", \"open\": " + String(an.open_waves) + ",\n"
    s += "  \"first_mismatch\": " + jstr(an.first_mismatch) + ",\n"
    s += "  \"functions\": {"
    var n = 0
    for it in an.by_fn.items():
        s += ("\n" if n == 0 else ",\n") + "    " + jstr(it.key) + ": " + String(it.value)
        n += 1
    s += "\n  }" if n else "}"
    s += _view_json(an, view, top)
    s += "\n}"
    return s^


def app_json(rundir: String, ref rows: List[AppRow], ref order: List[Int]) -> String:
    """The app list as JSON: one object per dispatch shown, and the totals over all of them."""
    var total = 0
    var bad = 0
    for r in rows:
        total += r.cycles
        bad += 1 if r.mism else 0
    var s = String("{\n  \"schema\": 1,\n  \"dir\": " + jstr(rundir) + ",\n  \"dispatches\": [")
    for j in range(len(order)):
        ref r = rows[order[j]]
        s += ("\n" if j == 0 else ",\n") + "    {\"kernel\": " + jstr(r.name) + ", \"cycles\": " + String(r.cycles) + ", \"waves\": " + String(r.waves) + ", \"top_cause\": " + jstr(r.cause) + ", \"open\": " + String(r.open) + ", \"mism\": " + String(r.mism) + ", \"dispatch\": " + String(r.dispatch) + "}"
    s += "\n  ],\n" if len(order) else "],\n"
    s += "  \"count\": " + String(len(rows)) + ", \"cycles\": " + String(total) + ", \"no_wave\": " + String(app_empty(rows)) + ", \"mism_dispatches\": " + String(bad) + "\n}"
    return s^


def rank_json(ref rep: RankReport, top: Int) -> String:
    """The rank table as JSON with the full kernel names, then the totals and the stage rows."""
    var s = String("{\n  \"schema\": 1,\n  \"kernels\": [")
    var n = min(top, len(rep.order)) if top > 0 else len(rep.order)
    for r in range(n):
        ref k = rep.kernels[rep.order[r]]
        s += ("\n" if r == 0 else ",\n") + "    {\"name\": " + jstr(k.name) + ", \"share\": " + fmt1(k.ns * 100, rep.total) + ", \"ms\": " + fmt1(k.ns, 1000000) + ", \"n\": " + String(k.n) + ", \"avg_us\": " + fmt1(k.ns, 1000 * k.n) + ", \"mid\": " + String((k.n + 1) // 2) + "}"
    s += "\n  ],\n" if n else "],\n"
    s += "  \"dispatches\": " + String(rep.rows) + ", \"kernel_count\": " + String(len(rep.kernels)) + ", \"kernel_ms\": " + fmt1(rep.total, 1000000) + ", \"span_ms\": " + fmt1(rep.last - rep.first, 1000000) + ",\n"
    s += "  \"busy_ms\": " + fmt1(rep.busy, 1000000) + ", \"window_ms\": " + fmt1(rep.b - rep.a, 1000000) + ", \"idle_percent\": " + fmt1((rep.b - rep.a - rep.busy) * 100, max(rep.b - rep.a, 1)) + ",\n"
    s += "  \"stages\": ["
    for i in range(len(rep.stages)):
        ref st = rep.stages[i]
        var wall = max(st.end - st.start, 1)
        var best = stage_top(st)
        s += ("\n" if i == 0 else ",\n") + "    {\"stage\": " + jstr(st.label) + ", \"wall_s\": " + fmt1(wall, 1000000000) + ", \"busy_s\": " + fmt1(st.busy, 1000000000) + ", \"idle_percent\": " + fmt1((wall - st.busy) * 100, wall) + ", \"top_kernel\": " + jstr(rep.kernels[best].name if best >= 0 else "") + "}"
    s += "\n  ]\n}" if len(rep.stages) else "]\n}"
    return s^


def occ_json(ref ks: List[Tuple[String, Int, String]]) -> String:
    """The kernels of a code object with the waves per SIMD each allows and what limits it."""
    var s = String("{\n  \"schema\": 1,\n  \"kernels\": [")
    for i in range(len(ks)):
        s += ("\n" if i == 0 else ",\n") + "    {\"name\": " + jstr(ks[i][0]) + ", \"waves\": " + String(ks[i][1]) + ", \"limit\": " + jstr(ks[i][2]) + "}"
    s += "\n  ]\n}" if len(ks) else "]\n}"
    return s^


def budget_json(file: String, dir: String, ref rules: List[RuleResult]) -> String:
    """A budget gate as JSON: each rule with its limit and what the capture has, and the verdict."""
    var bad = 0
    var s = String("{\n  \"schema\": 1,\n  \"file\": " + jstr(file) + ",\n  \"dir\": " + jstr(dir) + ",\n  \"rules\": [")
    for i in range(len(rules)):
        ref r = rules[i]
        bad += 1 if r.over else 0
        s += ("\n" if i == 0 else ",\n") + "    {\"rule\": " + jstr(r.rule) + ", \"limit\": " + String(r.limit) + ", \"have\": " + String(r.have) + ", \"over\": " + ("true" if r.over else "false") + "}"
    s += "\n  ],\n" if len(rules) else "],\n"
    s += "  \"verdict\": " + ("\"over\"" if bad else "\"ok\"") + "\n}"
    return s^

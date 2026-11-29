# --loops: the charged cycles rolled up per innermost loop of the kernel. A loop is a backward
# branch (s_cbranch_* / s_branch with a negative simm16) and the executed rows between its target
# and the branch. A short loop that polls memory (a glc load or an atomic, or s_sleep) is flagged
# spin: in a persistent kernel those cycles are blocks waiting at a grid barrier, not work.
from std.collections import Dict, List
from row import Analysis, lpad, pad

comptime SPIN_MAX = 16  # executed instructions in a body still read as a poll loop


def branch_target(pc: Int, size: Int, text: String) raises -> Int:
    """The target pc of a branch row, or -1 when the row is not a branch. objdump prints the simm16 unsigned."""
    if not (text.startswith("s_cbranch") or text.startswith("s_branch")):
        return -1
    var f = text.split()
    if len(f) < 2:
        return -1
    var imm = atol(String(f[len(f) - 1]), 10)
    if imm >= 0x8000:
        imm -= 0x10000
    return pc + size + 4 * imm


struct LoopCost(Copyable):
    var lo: Int  # the loop spans [lo, hi]: its target .. its backward branch
    var hi: Int
    var cycles: Int
    var n: Int  # executed instructions in the body
    var spin: Bool  # a short loop that polls memory
    var cause: String  # the cause with the most charged cycles inside

    def __init__(out self, lo: Int, hi: Int):
        self.lo = lo
        self.hi = hi
        self.cycles = 0
        self.n = 0
        self.spin = False
        self.cause = ""


struct LoopReport(Movable):
    var loops: List[LoopCost]  # the loops that ran, costliest first
    var outside: Int  # charged cycles outside every loop
    var spin_total: Int

    def __init__(out self):
        self.loops = List[LoopCost]()
        self.outside = 0
        self.spin_total = 0


def loop_report(ref an: Analysis) raises -> LoopReport:
    """The charged cycles of every innermost loop (data of --loops and its JSON)."""
    var pcs = List[Int]()
    for r in an.rows:
        pcs.append(r.pc)
    sort(pcs)
    var lps = List[LoopCost]()
    for a in pcs:
        ref r = an.rows[an.row_of(a)]
        var t = branch_target(r.pc, r.size, r.text)
        if t >= 0 and t <= r.pc:
            lps.append(LoopCost(t, r.pc))
    var causes = List[Dict[String, Int]]()
    for _ in range(len(lps)):
        causes.append(Dict[String, Int]())
    var rep = LoopReport()
    for a in pcs:
        ref r = an.rows[an.row_of(a)]
        var best = -1  # the innermost enclosing loop: the shortest span
        for i in range(len(lps)):
            if lps[i].lo <= a and a <= lps[i].hi and (best < 0 or lps[i].hi - lps[i].lo < lps[best].hi - lps[best].lo):
                best = i
        if best < 0:
            rep.outside += r.csum
            continue
        lps[best].cycles += r.csum
        lps[best].n += 1
        causes[best][r.cause] = causes[best].get(r.cause, 0) + r.csum
        if " glc" in r.text or "atomic" in r.text or r.text.startswith("s_sleep"):
            lps[best].spin = True
    var order = List[Int]()
    for i in range(len(lps)):
        if lps[i].n > 0:
            order.append(i)
    for i in range(1, len(order)):  # largest first
        var j = i
        while j > 0 and lps[order[j]].cycles > lps[order[j - 1]].cycles:
            order.swap_elements(j, j - 1)
            j -= 1
    for i in order:
        var l = lps[i].copy()
        l.spin = l.spin and l.n <= SPIN_MAX
        if l.spin:
            rep.spin_total += l.cycles
        var tv = -1
        for k in causes[i].keys():
            if causes[i][k] > tv:
                tv = causes[i][k]
                l.cause = k
        rep.loops.append(l^)
    return rep^


def print_loops(ref an: Analysis, top: Int) raises:
    var rep = loop_report(an)
    var g = max(an.grand, 1)
    print("     cycles    %  insts  range                 kind  top cause")
    var shown = 0
    for l in rep.loops:
        if shown >= top:
            break
        shown += 1
        print(pad(String(l.cycles), 11) + pad(String(l.cycles * 100 // g), 5) + pad(String(l.n), 7) + "  " + lpad(hex(l.lo) + ".." + hex(l.hi), 20) + pad("spin" if l.spin else "loop", 6) + "  " + l.cause)
    print(pad(String(rep.outside), 11) + pad(String(rep.outside * 100 // g), 5) + "         (outside every loop)")
    print("")
    print(String(len(rep.loops)), "loops;", String(rep.spin_total), "cycles (" + String(rep.spin_total * 100 // g) + "%) in spin loops, of", String(an.grand))

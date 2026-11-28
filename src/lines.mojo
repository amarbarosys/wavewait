# The DWARF source positions of a code object: `llvm-dwarfdump --debug-line` parsed once into a
# pc-sorted table and binary searched per row. A capture without a code object has no positions.
from std.collections import Dict, List
from std import subprocess
from row import Analysis, pad


struct LineMap(Movable):
    var addrs: List[Int]
    var lines: List[Int]
    var files: List[String]

    def __init__(out self):
        self.addrs = List[Int]()
        self.lines = List[Int]()
        self.files = List[String]()

    def lookup(self, pc: Int) -> Tuple[Int, String]:
        """The (line, file) of the row that covers pc: the last row with an address <= pc.
        (0, "") when the pc has no position."""
        var lo = 0
        var hi = len(self.addrs) - 1
        var best = -1
        while lo <= hi:
            var mid = (lo + hi) // 2
            if self.addrs[mid] <= pc:
                best = mid
                lo = mid + 1
            else:
                hi = mid - 1
        if best < 0:
            return (0, "")
        return (self.lines[best], self.files[best])


def fields(s: String) -> List[String]:
    """The whitespace separated fields of a line."""
    var out = List[String]()
    for f in s.split(" "):
        if f.byte_length() > 0:
            out.append(String(f))
    return out^


def parse_dwarf(text: String) raises -> LineMap:
    """The line table of an `llvm-dwarfdump --debug-line` dump: the file names, then the rows
    (address, line, file) in the order dwarfdump prints them (the address rises)."""
    var lm = LineMap()
    var names = Dict[Int, String]()
    var idx = -1
    for ln in text.split("\n"):
        var t = String(ln.strip())
        if t.startswith("file_names["):
            var a = t.find("[")
            var b = t.find("]")
            idx = atol(String(t[byte=a + 1 : b]).strip(), 10)
        elif t.startswith("name:") and idx >= 0:
            var a = t.find("\"")
            var b = t.rfind("\"")
            if a >= 0 and b > a:
                names[idx] = String(t[byte=a + 1 : b])
        elif t.startswith("0x"):
            var f = fields(t)
            if len(f) >= 4 and f[0].startswith("0x"):
                lm.addrs.append(atol(f[0], 16))
                lm.lines.append(atol(f[1], 10))
                lm.files.append(names.get(atol(f[3], 10), ""))
    return lm^


def load_dwarf(codeobj: String) raises -> LineMap:
    """The line table of a code object, read with llvm-dwarfdump."""
    return parse_dwarf(subprocess.run("llvm-dwarfdump --debug-line " + codeobj))


struct LineCost(Copyable):
    var file: String  # "" and line 0: the rows without debug info
    var line: Int
    var cycles: Int  # charged cycles of every row on this source line
    var n: Int
    var text: String  # the instructions, " | " apart

    def __init__(out self, file: String, line: Int):
        self.file = file
        self.line = line
        self.cycles = 0
        self.n = 0
        self.text = ""

    def key(self) -> String:
        return self.file + ":" + String(self.line) if self.line > 0 else "(no debug info)"


def line_costs(ref an: Analysis) raises -> List[LineCost]:
    """The charged cycles rolled up per source line, biggest first (the stable order of the first sighting breaks ties)."""
    var out = List[LineCost]()
    var at = Dict[String, Int]()
    for r in an.rows:
        var lc = LineCost(r.file if r.line > 0 else "", r.line if r.line > 0 else 0)
        var key = lc.key()
        if key not in at:
            at[key] = len(out)
            out.append(lc^)
        ref c = out[at[key]]
        c.cycles += r.csum
        c.n += 1
        c.text += (" | " if c.text != "" else "") + r.text
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j].cycles > out[j - 1].cycles:
            out.swap_elements(j, j - 1)
            j -= 1
    return out^


def print_by_line(ref an: Analysis) raises:
    """The costs rolled up per source line, biggest first (the DWARF positions of the capture)."""
    var cs = line_costs(an)
    print("   cycles   n  " + pad("source line", 34) + " instructions")
    var total = 0
    for c in cs:
        total += c.cycles
        print(pad(String(c.cycles), 8) + " " + pad(String(c.n), 3) + " " + pad(c.key(), 34) + " " + c.text)
    print("")
    print(String(total), "cycles over", String(len(cs)), "source lines (the table total is", String(an.grand), ")")

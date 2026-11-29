# The trace core: the SQTT decoder, the code map of a capture and the one walk that fills the
# row record (src/row.mojo). Every output (table, json, by-line, hints, diff, app, budget) reads
# that record; this module only produces it.
from std.collections import Dict, List
from std.os import stat, getenv
from std.os.path import exists
from std.sys import exit
from std import subprocess
from std.bit import count_trailing_zeros
from row import Analysis, Row, XL
from lines import LineMap, load_dwarf
from sqtt_table import STATE, NIBS, DLO, DMASK, SPECIAL, KIND


comptime WAVESTART = 1
comptime WAVEEND = 2
comptime INST = 3
comptime JUMP = 3
comptime IMM_MASK = 6
comptime TRACED_CU = 3  # the WGP the capture targets (rocprofv3 --att-target-cu 3, tools/att-capture.sh): the only one that emits instruction tokens

comptime TL_CAP = 64  # Gantt lanes kept in the timeline (the wave count itself is reported)

def bits(reg: UInt64, hi: Int, lo: Int) -> Int:
    return Int((reg >> UInt64(lo)) & ((UInt64(1) << UInt64(hi - lo + 1)) - 1))

struct Decoder(Movable):
    """Streaming decoder for the RDNA3 SQTT layout 3 nibble stream (tables in sqtt_table.mojo): next() stops on each packet the walk reads."""

    var data: List[UInt8]
    var state: Array[Int, 256]
    var nibs: Array[Int, 25]
    var dlo: Array[Int, 25]
    var dmask: Array[Int, 25]
    var special: Array[Int, 25]
    var kinds: Array[Int, 25]
    var reg: UInt64
    var pos: Int
    var nib_off: Int
    var nib_count: Int
    var time: Int
    var kind: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.state = materialize[STATE]()  # comptime tables, indexed at runtime
        self.nibs = materialize[NIBS]()
        self.dlo = materialize[DLO]()
        self.dmask = materialize[DMASK]()
        self.special = materialize[SPECIAL]()
        self.kinds = materialize[KIND]()
        self.reg = 0
        self.pos = 0
        self.nib_off = 0
        self.nib_count = 16
        self.time = 0
        self.kind = 0

    def rewind(mut self):
        self.reg, self.pos, self.nib_off, self.nib_count, self.time, self.kind = 0, 0, 0, 16, 0, 0

    def next(mut self) -> Bool:
        var n = len(self.data)
        while self.pos + ((self.nib_count + self.nib_off + 1) >> 1) <= n:
            var need = self.nib_count - self.nib_off
            if self.nib_off:
                self.reg = (self.reg >> 4) | (UInt64(self.data[self.pos] >> 4) << 60)
                self.pos += 1
            var byte_count = need >> 1
            if byte_count:
                var read_bytes = min(byte_count, 8)
                var chunk: UInt64 = 0
                for i in range(read_bytes):
                    chunk |= UInt64(self.data[self.pos + i]) << UInt64(8 * i)
                # a shift by 64 is undefined in Mojo, Python's gives 0
                self.reg = chunk if read_bytes == 8 else (self.reg >> UInt64(read_bytes * 8)) | (chunk << UInt64(64 - read_bytes * 8))
                self.pos += byte_count
            self.nib_off = need & 1
            if self.nib_off:
                self.reg = (self.reg >> 4) | (UInt64(self.data[self.pos] & 0xF) << 60)
            var op = self.state[Int(self.reg & 0xFF)]
            self.nib_count = self.nibs[op]
            var delta = Int((self.reg >> UInt64(self.dlo[op])) & UInt64(self.dmask[op]))
            if self.special[op] == 1 and bits(self.reg, 9, 9) == 1:
                delta = 0  # TS_DELTA_OR_MARK marker
            elif self.special[op] == 2:
                delta += 4  # TS_DELTA_SHORT
            self.time += delta
            self.kind = self.kinds[op]
            if self.kind:
                return True
        return False

    def wave(self) -> Int:
        if self.kind == WAVESTART:
            return bits(self.reg, 17, 13)
        if self.kind == WAVEEND:
            return bits(self.reg, 19, 15)
        if self.kind == INST:
            return bits(self.reg, 12, 8)
        return bits(self.reg, 11, 7)

    def simd(self) -> Int:
        return bits(self.reg, 9, 8) if self.kind == WAVESTART else bits(self.reg, 10, 9)

    def unit(self) -> Int:
        """The (cu, simd) of a WAVESTART/WAVEEND as one number, cu = wgp | sa << 3: the SE reports the
        waves of all its WGPs, only TRACED_CU's carry instruction tokens."""
        if self.kind == WAVESTART:
            return (bits(self.reg, 12, 10) | bits(self.reg, 7, 7) << 3) * 4 + bits(self.reg, 9, 8)
        return (bits(self.reg, 13, 11) | bits(self.reg, 8, 8) << 3) * 4 + bits(self.reg, 10, 9)


comptime PC_GET = 1  # s_getpc_b64: the sgpr pair holds the next pc
comptime PC_ADD = 2  # s_add_u32 of a literal to it
comptime PC_CALL = 3  # s_call_b64: a jump, and the sgpr pair holds the return pc
comptime PC_SET = 4  # s_setpc_b64: a jump to the sgpr pair
comptime PC_SWAP = 5  # s_swappc_b64 D, S: a jump to the pair S (addend holds S), and the pair D holds the return pc


struct Pcmap(Movable):
    """The code map of one capture: pc -> (size, first dword, text)."""

    var size: Dict[Int, Int]
    var word: Dict[Int, Int]
    var text: Dict[Int, String]
    var first: Int
    var symbol: String  # the kernel the code object was built from ("" when unknown)
    var names: Dict[Int, String]  # pc -> the function that starts there (a kernel, or a device function it calls)
    var regop: Dict[Int, Int]  # pc -> sgpr << 3 | PC_*: the instructions that compute a jump target
    var addend: Dict[Int, Int]  # pc -> the literal of its s_add_u32

    def __init__(out self):
        self.size = Dict[Int, Int]()
        self.word = Dict[Int, Int]()
        self.text = Dict[Int, String]()
        self.first = -1
        self.symbol = ""
        self.names = Dict[Int, String]()
        self.regop = Dict[Int, Int]()
        self.addend = Dict[Int, Int]()

    def add(mut self, pc: Int, size: Int, word: Int, text: String) raises:
        self.size[pc] = size
        self.word[pc] = word
        self.text[pc] = text
        self.first = pc if self.first < 0 else min(self.first, pc)
        var op = PC_GET if text.startswith("s_getpc_b64 s[") else (PC_CALL if text.startswith("s_call_b64 s[") else (PC_SET if text.startswith("s_setpc_b64 s[") else 0))
        if op:
            var at = text.find("[") + 1
            self.regop[pc] = atol(text[byte=at:text.find(":", at)]) << 3 | op
        elif text.startswith("s_swappc_b64 s["):  # s_swappc_b64 s[30:31], s[12:13]: LLVM's call of a non-inlined function
            var d = text.find("[") + 1
            var s = text.find("[", d) + 1
            self.regop[pc] = atol(text[byte=d:text.find(":", d)]) << 3 | PC_SWAP
            self.addend[pc] = atol(text[byte=s:text.find(":", s)])
        elif text.startswith("s_add_u32 s"):  # s_add_u32 s82, s82, 0x47e4: the low half of a pc-relative address
            var f = text.split(" ")
            if len(f) == 4 and f[1] == f[2].replace(",", "") + "," and f[3].startswith("0x"):
                self.regop[pc] = atol(f[2].replace(",", "")[byte=1:]) << 3 | PC_ADD
                self.addend[pc] = atol(f[3][byte=2:], 16)



struct Table(Movable):
    """Per-pc cycle totals of one capture: as issued (total/peak) and with the waits charged (ctotal/cpeak)."""

    var order: List[Int]  # first-seen order, the tie order of the Python table
    var first: Int
    var total: List[Int]  # all six flat by (pc - first) // 4: the walk adds to them once per issue
    var count: List[Int]
    var peak: List[Int]
    var ctotal: List[Int]
    var cpeak: List[Int]
    var exposed: List[Int]  # SIMD idle cycles charged here, in XL units
    var ord: List[Int32]  # flat by pc: the row's ordinal in `order`
    var cc: List[Int]  # charged cycles by row ordinal * NCAUSE + cause: the cause of every issue, summed
    var bmin: Dict[Int, Int]  # branch pc -> min / max times one ended wave took it (op 3) ...
    var bmax: Dict[Int, Int]
    var emin: Dict[Int, Int]  # ... and executed it, taken (op 3) or not (op 4)
    var emax: Dict[Int, Int]

    def __init__(out self, first: Int, n: Int):
        self.order = List[Int]()
        self.first = first
        self.total = List[Int](length=n, fill=0)
        self.count = List[Int](length=n, fill=0)
        self.peak = List[Int](length=n, fill=0)
        self.ctotal = List[Int](length=n, fill=0)
        self.cpeak = List[Int](length=n, fill=0)
        self.exposed = List[Int](length=n, fill=0)
        self.ord = List[Int32](length=n, fill=0)
        self.cc = List[Int]()
        self.bmin = Dict[Int, Int]()
        self.bmax = Dict[Int, Int]()
        self.emin = Dict[Int, Int]()
        self.emax = Dict[Int, Int]()

    def i(self, a: Int) -> Int:
        return (a - self.first) >> 2

    def add(mut self, a: Int, d: Int, c: Int, z: Int):
        var i = self.i(a)
        if self.count[i] == 0:
            self.ord[i] = Int32(len(self.order))
            self.order.append(a)
            self.peak[i] = d
            self.cpeak[i] = c
            for _ in range(NCAUSE):
                self.cc.append(0)
        self.cc[Int(self.ord[i]) * NCAUSE + z] += c
        self.total[i] += d
        self.count[i] += 1
        self.peak[i] = max(self.peak[i], d)
        self.ctotal[i] += c
        self.cpeak[i] = max(self.cpeak[i], c)

    def charge(mut self, a: Int, extra: Int, own: Int, z: Int):
        """Add held cycles to the wait's sample already counted (own = what the wait itself took to issue), under the wait's cause z."""
        var i = self.i(a)
        self.cc[Int(self.ord[i]) * NCAUSE + z] += extra
        self.ctotal[i] += extra
        self.cpeak[i] = max(self.cpeak[i], own + extra)


comptime CLASSES = "vskbrmgi"  # the classes pclass returns; a pc's mask holds one bit each, so the walk never compares text


def pclass(kind: Int, op: Int) -> Int:
    """The mask bit of the instruction class a packet can belong to (the CLASS table of the retired Python analyzer)."""
    if kind == INST:
        if op == 0 or op == 0x72:
            return 1 << 1  # s
        if op == 1:
            return 1 << 2  # k
        if op >= 3 and op <= 5:
            return 1 << 3  # b
        if op == 9:
            return 1 << 5  # m
        if op == 0x13:
            return 1 << 4  # r
        if op >= 0x1C and op <= 0x36:  # FLAT, GLOBAL, LDS, then BUF 0x2f-0x36 (buffer_gl*_inv of every grid barrier)
            return 1 << 6  # g
        return 1  # v: VALU reported as INST: transcendental, 64-bit, cmpx
    return 1 << 7 if kind >= 5 else 1  # i: IMMEDIATE, IMMEDIATE_MASK / v: VALUINST


def cname(bit: Int) -> String:
    return String(CLASSES[byte=Int(count_trailing_zeros(bit))])


def starts_any(t: String, prefixes: List[String]) -> Bool:
    for p in prefixes:
        if t.startswith(p):
            return True
    return False


def fits(c: String, t: String) -> Bool:
    var mem: List[String] = ["global_", "flat_", "ds_", "buffer_", "scratch_"]
    if c == "v":
        return t.startswith("v_")
    if c == "s":
        var not_salu: List[String] = ["s_load", "s_buffer_load", "s_dcache", "s_cbranch", "s_branch", "s_barrier", "s_waitcnt", "s_clause", "s_code_end"]
        return t.startswith("s_") and not starts_any(t, not_salu)
    if c == "k":
        return starts_any(t, ["s_load", "s_buffer_load", "s_dcache"])
    if c == "b":
        return starts_any(t, ["s_cbranch", "s_branch", "s_call", "s_setpc", "s_swappc"])
    if c == "r":
        return t.startswith("s_barrier")
    if c == "m":
        return t.startswith("s_sendmsg")
    if c == "g":
        return starts_any(t, mem)
    return starts_any(t, ["s_waitcnt", "s_clause", "s_nop", "s_sleep", "s_endpgm", "s_set", "s_inst", "s_icache", "s_version"]) or starts_any(t, mem)


comptime WAIT = 1 << 8  # s_waitcnt / s_barrier: holds the wave, the next issue pays for it
comptime CODE_END = 1 << 9  # s_code_end: no wave runs there
comptime REGOP = 1 << 10  # the instruction computes a jump target (regops holds how)
comptime LINE = 1 << 11  # the instruction starts or crosses a 128 B code line (a cold line costs a fetch)
comptime HAS = 1 << 14
comptime DELAY = 1 << 15


@always_inline
def at(ref m: List[UInt16], first: Int, a: Int) -> Int:
    """The mask of pc a, 0 off the map."""
    var i = (a - first) >> 2
    return Int(m.unsafe_ptr()[i]) if 0 <= i and i < len(m) and a & 3 == 0 else 0


@always_inline
def flat(ref m: List[UInt8], first: Int, a: Int) -> Int:
    """A flat byte of pc a (its size), the pc being in the map."""
    return Int(m.unsafe_ptr()[(a - first) >> 2])


struct Flat(Movable):
    """The code map as flat lists by (pc - first) // 4, built once per code map: the walk never hashes a pc or compares text."""

    var mask: List[UInt16]  # which packet classes fit the instruction there, and the WAIT/CODE_END/REGOP/HAS/DELAY bits
    var size: List[UInt8]
    var regop: List[UInt16]  # sgpr << 3 | PC_* (0: none)
    var kind: List[UInt8]  # text_cause

    def __init__(out self, ref pm: Pcmap) raises:
        var top = pm.first
        for a in pm.text.keys():
            top = max(top, a)
        var n = (top - pm.first) // 4 + 1
        self.mask = List[UInt16](length=n, fill=0)
        self.size = List[UInt8](length=n, fill=0)
        self.regop = List[UInt16](length=n, fill=0)
        self.kind = List[UInt8](length=n, fill=0)
        for it in pm.text.items():
            var t = it.value
            var v = HAS | (DELAY if t.startswith("s_delay_alu") else 0) | (WAIT if is_wait(t) else 0) | (CODE_END if t.startswith("s_code_end") else 0)
            for i in range(8):
                if fits(String(CLASSES[byte=i]), t):
                    v |= 1 << i
            var k = (it.key - pm.first) // 4
            var sz = pm.size[it.key]
            if it.key % 128 == 0 or it.key // 128 != (it.key + sz - 1) // 128:
                v |= LINE
            self.kind[k] = UInt8(text_cause(t))
            if it.key in pm.regop:
                v |= REGOP
                self.regop[k] = UInt16(pm.regop[it.key])
            self.mask[k] = UInt16(v)
            self.size[k] = UInt8(sz)


def lit(t: String) raises -> Int:
    """The last operand of an instruction as a number: 0x2d248, lit(0xffffffff), -1."""
    var parts = t.split(" ")
    var v = String(parts[len(parts) - 1].replace("lit(", "").replace(")", ""))
    return atol(v[byte=2:], 16) if v.startswith("0x") else atol(v)


def far_target(ref pm: Pcmap, a: Int) raises -> Int:
    """Where the s_setpc_b64 at a jumps when it ends LLVM's long branch (s_getpc_b64; s_add_u32 lo; s_addc_u32 hi;
    s_setpc_b64): the pc after s_getpc_b64 plus the 64-bit literal. -1 for any other s_setpc (a return)."""
    if not (pm.text.get(a, "").startswith("s_setpc_b64") and pm.text.get(a - 20, "").startswith("s_getpc_b64")
            and pm.text.get(a - 16, "").startswith("s_add_u32") and pm.text.get(a - 8, "").startswith("s_addc_u32")):
        return -1
    var off = (lit(pm.text[a - 8]) & 0xFFFFFFFF) << 32 | (lit(pm.text[a - 16]) & 0xFFFFFFFF)
    return a - 16 + (off - (1 << 64) if off >> 63 else off)


def is_wait(t: String) -> Bool:
    return t.startswith("s_waitcnt") or t.startswith("s_barrier")


comptime NCAUSE = 13  # the causes below; WAVE_START .. VMEM_ISSUE are what an instruction's text says, the rest the walk decides per issue
comptime WAVE_START = 0
comptime BARRIER = 4
comptime DEPCTR = 5
comptime FETCH = 10
comptime ISSUE_WAIT = 11
comptime ISSUE = 12


def cause_names() -> List[String]:
    return ["wave start", "mem", "lds/smem", "mem+lds/smem", "barrier", "depctr", "valu dep", "lds queue", "salu dep", "vmem issue", "fetch", "issue wait", "issue"]


def text_cause(t: String) -> Int:
    """The cause an instruction's text names: a wait keeps it for every cycle it holds the wave, any other one only
    when the walk finds no better (see analyze_paths)."""
    if t.startswith("s_barrier"):
        return BARRIER
    if t.startswith("s_waitcnt_depctr"):
        return DEPCTR
    if t.startswith("s_waitcnt"):
        var vm = "vmcnt" in t or "vscnt" in t
        var lgkm = "lgkmcnt" in t
        return 3 if vm and lgkm else (1 if vm else 2)
    if t.startswith("v_"):
        return 6
    if t.startswith("ds_"):
        return 7
    if t.startswith("s_"):
        return 8
    return 9


def read_pcmap(path: String) raises -> Pcmap:
    """Read pcmap.tsv: pc, size, first dword, text (one instruction per line)."""
    var pm = Pcmap()
    for line in open(path, "r").read().split("\n"):  # splitlines() also splits at tabs
        if not line:
            continue
        var f = line.split("\t", 3)
        pm.add(atol(f[0], 10), atol(f[1], 10), atol(f[2], 10), String(f[3]))
    return pm^

def analyze(dir: String, tl_cap: Int, codeobj: String = "") raises -> Analysis:
    """Analyse a capture directory: the blobs and the pcmap.tsv next to them."""
    var pm = read_pcmap(dir + "/pcmap.tsv")
    var paths = List[String]()
    var b = 0
    while exists(dir + "/blob_" + String(b) + ".bin"):
        paths.append(dir + "/blob_" + String(b) + ".bin")
        b += 1
    var an = analyze_paths(paths^, pm^, dir, tl_cap, codeobj, True)
    an.codeobj = dir + "/codeobj.out" if exists(dir + "/codeobj.out") else ""
    return an^


def pcmap_of(codeobj: String) raises -> Pcmap:
    """The code map of a code object, built in Mojo: llvm-objdump disassembly, pc -> (size, dword, text).

    The system LLVM prints the gfx11 VOP3 forms correctly (ROCm's objdump prints some of them as
    .long and shifts every later pc)."""
    var pm = Pcmap()
    var out = subprocess.run("/usr/bin/llvm-objdump -d --mcpu=gfx1100 '" + codeobj + "'")
    for line in out.split("\n"):
        var cut = line.find("//")
        if cut < 0:
            if pm.symbol == "" and line.find("<") >= 0:  # the symbol header of the disassembly
                var open = line.find("<")
                var close = line.find(">", open)
                if close > open:
                    pm.symbol = String(String(line[byte=open + 1:close]))
            if line.endswith(">:") and line.find(" <") > 0:  # "0000000000037800 <name>:", one per function
                pm.names[atol(String(line[byte=0:line.find(" <")]), 16)] = String(line[byte=line.find(" <") + 2:line.byte_length() - 2])
            continue
        var text = String(line[byte=0:cut].strip())
        var tail = String(String(line[byte=cut + 2:]).lstrip("/ ").strip())  # "000000001900: BF850002"
        var colon = tail.find(":")
        if colon < 0:
            continue
        var pc = atol(String(tail[byte=0:colon].strip()), 16)
        var size = 0
        var word = 0
        for w in tail[byte=colon + 1:].strip().split(" "):
            if not w:
                continue
            if w.startswith("<"):  # a branch's target symbol follows its dwords
                break
            size += 4
            if size == 4:
                word = atol(String(w), 16)  # the first dword of the instruction
        if size:
            pm.add(pc, size, word, text)
    return pm^


def occupancy(codeobj: String) raises -> List[Tuple[String, Int, String]]:
    """Per kernel of a gfx1100 code object: (name, waves per SIMD it allows, what limits it: vgpr, lds or waves).
    LLVM's rules (AMDGPUBaseInfo getNumWavesPerEUWithNumVGPRs, AMDGPUSubtarget getOccupancyWithWorkGroupSizes),
    checked against hipcc's `; Occupancy:` comment (fixtures/occ)."""
    var out = List[Tuple[String, Int, String]]()
    var blocks = subprocess.run("/usr/bin/llvm-readelf --notes '" + codeobj + "'").split("\n  - ")
    for i in range(1, len(blocks)):
        var kv = Dict[String, String]()
        for line in blocks[i].split("\n"):
            var c = line.find(":")
            if line.startswith("    .") and not line.startswith("     ") and c > 0:
                kv[String(line[byte=4:c])] = String(line[byte=c + 1 :].strip())
        if ".vgpr_count" not in kv:
            continue
        var wave = atol(kv.get(".wavefront_size", "32"))
        var gran = 24 if wave == 32 else 12  # 1536 physical VGPRs (wave32), 768 (wave64)
        var vg = atol(kv[".vgpr_count"])
        var by_v = 16 if vg < gran else min(max((1536 if wave == 32 else 768) // ((vg + gran - 1) // gran * gran), 1), 16)
        var lds = atol(kv.get(".group_segment_fixed_size", "0"))
        var by_l = 16
        if lds > 0:
            var wgp = kv.get(".workgroup_processor_mode", "0") == "1"  # WGP: 128 KB over 4 SIMDs; CU: 64 KB over 2
            var wgs = (131072 if wgp else 65536) // lds
            var wg_waves = (atol(kv.get(".max_flat_workgroup_size", "1024")) + wave - 1) // wave
            by_l = 1 if wgs == 0 else min(16, (wgs * wg_waves + (3 if wgp else 1)) // (4 if wgp else 2))
        var n = min(by_v, by_l)
        out.append((kv.get(".name", ""), n, "waves" if n == 16 else ("vgpr" if by_v <= by_l else "lds")))
    return out^


def analyze_paths(paths: List[String], pm: Pcmap, label: String, tl_cap: Int, codeobj: String = "", strict: Bool = True, simd: Int = -1, starts: List[Int] = List[Int](), entry: Int = -1) raises -> Analysis:
    """The one walk of the trace: decode every blob, fill the row record and the per-wave timeline.

    paths are the raw SQTT files (blob_N.bin of a capture dir, the .att of a dispatch). strict
    makes an empty trace a failure; the app mode reads dispatches without instruction packets. simd: the traced SIMD
    when known (AMD's decoder names it in rocprofv3's filenames.json), else found from the trace; starts: AMD's waves
    of the dispatch (slot << 40 | start time), the only ones walked when given; entry: the kernel's first pc (the lowest pc
    of the code object when unknown or not in the map)."""
    var start_pc = entry if entry in pm.text else pm.first
    var fl = Flat(pm)
    ref fit = fl.mask
    var f0 = pm.first
    var tab = Table(f0, len(fit))
    var mismatches = 0
    var an = Analysis()
    an.dir = label
    an.kernel = pm.names.get(start_pc, pm.symbol)  # the function the waves enter, not the lowest one of the object
    var tl_lane = List[Int](length=32, fill=-1)  # by wave slot: timeline lane (-1: none, or past the cap)
    var tl_last = List[Int](length=32, fill=-1)  # and the index of its last timeline entry
    var dump_s = getenv("WAVEWAIT_PACKETS", "-1")  # debug: print the packets of one wave slot (a number) or of every walked wave (all)
    var dump_all = dump_s == "all"
    var dump_w = -1 if dump_all else atol(dump_s, 10)
    var only_w = atol(getenv("WAVEWAIT_ONLY", "-1"), 10)  # check: walk one wave slot (never two waves alive at once)
    var cu_waves = List[Int](length=16, fill=0)  # WAVESTARTs per CU (wgp | sa << 3) in the blobs without instruction packets: says why a trace is empty
    var any_inst = False
    var keep = Dict[Int, Bool]()
    for k in starts:
        keep[k] = True
    for path in paths:
        var p = Decoder(open(path, "r").read_bytes(stat(path).st_size))  # unsized read_bytes() peaks at ~5x the file
        # pass 1: skip blobs without instruction packets, and find the SIMD the instruction packets belong to: the
        # one where every packet's wave slot is alive (slots repeat across the SIMDs of TRACED_CU, so a wrong SIMD
        # walks other waves' packets; rocprofv3 ATT traced SIMD 3 on examples/diverge.hip)
        var has_inst = False
        var alive = List[Int](length=4, fill=0)  # wave slot bitmask per SIMD of TRACED_CU
        var cand = 0xF
        var seen = 0  # packets judged; 1024 decide (the SIMDs still left then are indistinguishable: take the lowest)
        while (not has_inst or (simd < 0 and cand & (cand - 1) and seen < 1024)) and p.next():
            if p.kind == WAVESTART:
                cu_waves[p.unit() // 4] += 1
            if (p.kind == WAVESTART or p.kind == WAVEEND) and p.unit() // 4 == TRACED_CU:
                alive[p.simd()] = alive[p.simd()] | 1 << p.wave() if p.kind == WAVESTART else alive[p.simd()] & ~(1 << p.wave())
            elif p.kind >= INST and not (p.kind == INST and bits(p.reg, 19, 13) >= 0x50 and bits(p.reg, 19, 13) <= 0x66):
                has_inst = True  # any instruction token: a kernel of only VALU and s_nop/s_sleep emits no INST packet
                seen += 1 if has_inst else 0
                var m = bits(p.reg, 23, 8) if p.kind == IMM_MASK else 1 << p.wave()
                var keep = cand
                for sd in range(4):
                    if alive[sd] & m != m:
                        keep &= ~(1 << sd)
                cand = keep if keep else cand  # a packet no SIMD explains (a wave started before the trace) decides nothing
        any_inst = any_inst or has_inst
        if not has_inst:
            continue
        # the traced (cu, simd): AMD's when given (slot liveness cannot tell two SIMDs apart that run alike: kinestride's
        # smooth kernel walked SIMD 1 for SIMD 3), else the search's, the lowest when still ambiguous
        var tu = TRACED_CU * 4 + (simd if simd >= 0 else Int(count_trailing_zeros(cand)))
        p.rewind()
        var pc = List[Int](length=32, fill=-1)  # by wave slot, -1: no wave walked there
        var alive_n = 0
        var last = List[Int](length=32, fill=0)
        var prev = List[Int](length=32, fill=-1)  # pc of the wave's previous traced instruction
        var prev_d = List[Int](length=32, fill=0)  # and the delta it issued with
        var regs = Dict[Int, Int]()  # wave << 8 | sgpr -> the pc it holds: no packet names the target of a call or an s_setpc
        # exposed cycles: every cycle the SIMD issued nothing is shared by the k waves alive then; g is that
        # share summed over time (XL units), a wave takes g - g_last when it issues, charged where the cycles go
        var g = 0
        var g_last = List[Int](length=32, fill=0)  # by wave slot (5 bits): no hashing per issue
        # issue wait: iss counts the cycles in which the SIMD issued anything; iss_last[w] is its value just after the
        # wave's own last issue, so iss - iss_last[w] is the cycles other waves issued in since
        var iss = 0
        var iss_last = List[Int](length=32, fill=0)
        var t_prev = -1
        var issued = False  # an instruction issued at t_prev (its cycle is not idle)
        var idle_n = 0
        var occ = 0
        var span = 0
        var occ_max = 0
        var bcount = Dict[Int, Int]()  # branch pc << 5 | wave slot -> executions << 32 | takes of the wave alive in that slot
        var ended = 0  # traced waves ended so far
        var lost = 0  # wave slots whose packets stopped matching the code (a trap handler: CWSR save on preemption)
        while p.next():
            var w = p.wave()
            var traced = p.kind >= INST or ((p.kind == WAVESTART or p.kind == WAVEEND) and p.unit() == tu)
            if traced and p.time != t_prev:
                var k = alive_n
                if t_prev >= 0 and k > 0:
                    var idle = max(0, p.time - t_prev - (1 if issued else 0))
                    idle_n += idle
                    occ += (p.time - t_prev) * k
                    span += p.time - t_prev
                    occ_max = max(occ_max, k)
                    g += idle * (XL // k)
                t_prev = p.time
                iss += 1 if issued else 0
                issued = False
            if p.kind == WAVESTART and p.unit() == tu and (only_w < 0 or w == only_w) and (not starts or (w << 40 | p.time) in keep):
                g_last[w] = g
                iss_last[w] = iss
                alive_n += 1 if pc[w] < 0 else 0
                pc[w] = start_pc
                last[w] = p.time
                prev[w] = -1
                prev_d[w] = 0
                an.waves += 1
                if dump_all or w == dump_w:
                    print("WAVE t=" + String(p.time) + " w=" + String(w) + " start")
                if an.lanes < tl_cap:
                    tl_lane[w] = an.lanes
                    an.lanes += 1
                else:
                    tl_lane[w] = -1
                tl_last[w] = -1
            elif p.kind >= INST:
                # IMMEDIATE_MASK: one immediate for every wave in its mask; a bit mask, not a list (no allocation per packet)
                var tmask = bits(p.reg, 23, 8) if p.kind == IMM_MASK else 1 << w
                while tmask:
                    var w = count_trailing_zeros(tmask)
                    tmask &= tmask - 1
                    if pc[w] < 0 or lost >> w & 1:
                        continue
                    var opv = bits(p.reg, 19, 13)
                    if p.kind == INST and opv >= 0x50 and opv <= 0x66:
                        continue  # OTHER_ ops: memory ops of the other SIMD
                    var a = pc[w]
                    while at(fit, f0, a) & DELAY:  # never emits a packet
                        a += flat(fl.size, f0, a)
                    if not at(fit, f0, a) & HAS:  # walked off the code map (wrong code object): drop the wave
                        mismatches += 1
                        pc[w] = -1
                        alive_n -= 1
                        continue
                    var cb = pclass(p.kind, opv)
                    var bb = a
                    var found = False
                    for _ in range(3):  # skip instructions this packet cannot belong to (untraced)
                        var bm = at(fit, f0, bb)
                        if not bm & HAS:
                            break
                        if bm & cb:
                            a = bb
                            found = True
                            break
                        bb += flat(fl.size, f0, bb)
                        while at(fit, f0, bb) & DELAY:
                            bb += flat(fl.size, f0, bb)
                    if not found and not at(fit, f0, a) & cb:
                        mismatches += 1
                        if an.first_mismatch == "":
                            an.first_mismatch = "wave " + String(w) + " pc " + hex(a) + " packet class '" + cname(cb) + "' op " + hex(opv) + " at instruction: " + pm.text[a]
                        lost |= 1 << w  # as AMD's stitcher: the rest of the wave is not this code, walk none of it
                        continue
                    var am = at(fit, f0, a)
                    if am & CODE_END:  # packet after s_endpgm (late immediate, slot reuse): drop the wave
                        mismatches += 1
                        pc[w] = -1
                        alive_n -= 1
                        continue
                    var d = p.time - last[w]
                    var ch = d  # charged delta: the wait keeps the cycles it held
                    if prev[w] >= 0 and at(fit, f0, prev[w]) & WAIT and d > 1:
                        tab.charge(prev[w], d - 1, prev_d[w], flat(fl.kind, f0, prev[w]))  # the wait held the wave; the instruction itself issued in 1
                        ch = 1
                        var li = tl_last[w]
                        if li >= 0:
                            an.tl_cyc[li] = an.tl_cyc[li] + (d - 1)
                    if dump_all or w == dump_w:  # slot, time, cycles since the wave's last issue, charged cycles, where it landed
                        print("PKT t=" + String(p.time) + " w=" + String(w) + " d=" + String(d) + " c=" + String(ch) + " pc=" + hex(a) + " sz=" + String(flat(fl.size, f0, a)) + " op=" + hex(opv) + " class=" + cname(cb) + (" ok " if found else " MISS ") + pm.text[a])
                    var z = flat(fl.kind, f0, a)  # the cause of this issue: the first of a wave is its start, a wait keeps its text,
                    if prev[w] < 0:  # a short one is an issue, a long one on a cold code line a fetch, one while other waves
                        z = WAVE_START  # kept the SIMD busy half of the cycles since this wave's last issue a queue wait,
                    elif am & WAIT:  # else what the text says
                        pass
                    elif ch <= 8:
                        z = ISSUE
                    elif ch >= 150 and am & LINE:
                        z = FETCH
                    elif 2 * (iss - iss_last[w]) >= d - 1:
                        z = ISSUE_WAIT
                    tab.add(a, d, ch, z)
                    iss_last[w] = iss + 1  # this cycle counts once it closes
                    var x = g - g_last[w]
                    g_last[w] = g
                    var xa = prev[w] if ch < d else a
                    tab.exposed[tab.i(xa)] += x
                    issued = True
                    var lane = tl_lane[w]
                    if lane >= 0:
                        an.tl_wave.append(lane)
                        an.tl_pc.append(a)
                        an.tl_cyc.append(ch)
                        tl_last[w] = len(an.tl_cyc) - 1
                    last[w] = p.time
                    prev[w] = a
                    prev_d[w] = ch
                    var az = flat(fl.size, f0, a)
                    var rop = Int(fl.regop.unsafe_ptr()[(a - f0) >> 2]) if am & REGOP else 0
                    var rkey = w << 8 | rop >> 3
                    if rop & 7 == PC_GET or rop & 7 == PC_CALL:
                        regs[rkey] = a + az
                    elif rop & 7 == PC_ADD and rkey in regs:
                        regs[rkey] = (regs[rkey] + pm.addend[a]) & 0xFFFFFFFF
                    if rop & 7 == PC_CALL:  # hand-written Sp3 kernels (MIOpen's convs) call subroutines
                        var off = pm.word[a] & 0xFFFF
                        pc[w] = a + az + 4 * (off - 0x10000 if off & 0x8000 else off)
                    elif rop & 7 == PC_SWAP and (w << 8 | pm.addend[a]) in regs:  # a call of a device function
                        pc[w] = regs[w << 8 | pm.addend[a]]
                        regs[rkey] = a + az  # where its s_setpc_b64 returns
                    elif p.kind == INST and opv == JUMP:  # taken branch: simm16 dwords after the next pc
                        if a not in tab.bmin:  # a wave that ended before this branch first ran took and ran it 0 times
                            tab.bmin[a] = 0 if ended else -1
                            tab.bmax[a] = 0 if ended else -1
                            tab.emin[a] = tab.bmin[a]
                            tab.emax[a] = tab.bmin[a]
                        bcount[a << 5 | w] = bcount.get(a << 5 | w, 0) + (1 << 32 | 1)
                        var off = pm.word[a] & 0xFFFF
                        pc[w] = a + az + 4 * (off - 0x10000 if off & 0x8000 else off)
                    elif p.kind == INST and opv == 4:  # a branch not taken: it falls through, but it ran
                        if a not in tab.bmin:
                            tab.bmin[a] = 0 if ended else -1
                            tab.bmax[a] = 0 if ended else -1
                            tab.emin[a] = tab.bmin[a]
                            tab.emax[a] = tab.bmin[a]
                        bcount[a << 5 | w] = bcount.get(a << 5 | w, 0) + (1 << 32)
                        pc[w] = a + az
                    elif p.kind == INST and opv == 5 and far_target(pm, a) >= 0:  # s_setpc_b64 of a long branch
                        pc[w] = far_target(pm, a)
                    elif rop & 7 == PC_SET and rkey in regs:
                        pc[w] = regs[rkey]
                    else:
                        pc[w] = a + az
            elif p.kind == WAVEEND and p.unit() == tu and pc[w] >= 0:
                an.xtail += g - g_last[w]  # idle after its last traced issue (s_endpgm is never traced)
                ended += 1
                for b in tab.bmin.keys():  # wave-level divergence: did this wave run and take each branch as often as the others
                    var v = bcount.pop(b << 5 | w, 0)
                    var took = v & 0xFFFFFFFF
                    tab.bmin[b] = took if tab.bmin[b] < 0 else min(tab.bmin[b], took)
                    tab.bmax[b] = max(tab.bmax[b], took)
                    tab.emin[b] = v >> 32 if tab.emin[b] < 0 else min(tab.emin[b], v >> 32)
                    tab.emax[b] = max(tab.emax[b], v >> 32)
                pc[w] = -1
                alive_n -= 1
                lost &= ~(1 << w)
        an.open_waves += alive_n
        an.idle += idle_n
        an.occ += occ
        an.span += span
        an.occ_max = max(an.occ_max, occ_max)
    an.mismatches = mismatches
    if not tab.order:
        if strict and mismatches:  # packets were there: every wave lost the code at its first one (wrong entry or object)
            print("FAIL walk: " + String(mismatches) + " packets matched no instruction, 0 walked; first: " + an.first_mismatch)
            exit(3)
        if strict:
            var n = 0
            var cus = String("")
            for c in range(16):
                n += cu_waves[c]
                cus += ("," if cus else "") + String(c) if cu_waves[c] else ""
            var how = "capture with tools/att-capture.sh (README Limits)"
            if any_inst:
                print("FAIL trace: instruction packets found but no wave was walked (no WAVESTART of the traced SIMD)")
            elif cu_waves[TRACED_CU]:
                print("FAIL trace: no instruction packets: " + String(n) + " waves started on CU " + cus + ", " + String(cu_waves[TRACED_CU]) + " on CU 3, but none issued an instruction token: the capture did not trace CU 3 (rocprofv3 --att-target-cu 3, tools/att-capture.sh, README Limits)")
            elif n:
                print("FAIL trace: no instruction packets: " + String(n) + " waves started on CU " + cus + ", 0 on CU 3 (the only CU that emits instruction tokens): launch 192 or more workgroups, " + how)
            else:
                print("FAIL trace: no instruction packets: no wave started in the trace: launch 192 or more workgroups so that a wave lands on CU 3, " + how)
            exit(1)
        return an^
    var names = cause_names()
    for a in tab.order:
        var r = Row(a, pm.size[a], pm.text[a])
        r.waves = tab.count[tab.i(a)]
        r.sum = tab.total[tab.i(a)]
        r.mx = tab.peak[tab.i(a)]
        r.csum = tab.ctotal[tab.i(a)]
        r.cmx = tab.cpeak[tab.i(a)]
        r.xsum = tab.exposed[tab.i(a)]
        r.bmin = tab.bmin.get(a, -1)
        r.bmax = tab.bmax.get(a, -1)
        r.emin = tab.emin.get(a, -1)
        r.emax = tab.emax.get(a, -1)
        an.xgrand += r.xsum
        var o = Int(tab.ord[tab.i(a)]) * NCAUSE
        var best = 0
        for z in range(NCAUSE):  # the row's cause: the one holding most of its cycles (the first of equals)
            if tab.cc[o + z] > tab.cc[o + best]:
                best = z
            if tab.cc[o + z]:
                an.by_cause[names[z]] = an.by_cause.get(names[z], 0) + tab.cc[o + z]
        r.cause = names[best]
        an.rows.append(r)
        an.idx[a] = len(an.rows) - 1
        var f_at = -1  # the function holding a: the highest start at or below it
        for s in pm.names.keys():
            f_at = s if s <= a and s > f_at else f_at
        if f_at >= 0:
            an.by_fn[pm.names[f_at]] = an.by_fn.get(pm.names[f_at], 0) + tab.ctotal[tab.i(a)]
        an.grand += tab.ctotal[tab.i(a)]
    # the DWARF source positions, when the caller wants them and the capture ships the code
    # object it was built from (llvm-dwarfdump is a child process: it costs its own memory)
    if codeobj != "" and exists(codeobj):
        var lm = load_dwarf(codeobj)
        for i in range(len(an.rows)):
            var hit = lm.lookup(an.rows[i].pc)
            an.rows[i].line = hit[0]
            an.rows[i].file = hit[1]
    return an^

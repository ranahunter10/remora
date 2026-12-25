"""Kill test K3: is ONE instruction per wire clock enough to be a real target?

This is a dry run, not RTL and not our final instruction set.  It asks whether
one 32-bit instruction format, executed once per clock edge that the OTHER side
sends, can answer three real protocols in time:

  1. SPI flash target   (opcodes 03h read and 9Fh identify, SPI mode 0)
  2. JTAG target        (all 16 TAP states, 32-bit ID code; no BYPASS)
  3. RMII receiver      (100 Mbit/s Ethernet, two bits per 50 MHz edge)

Rules the model obeys, because the hardware will have to:

  R1  Nothing happens without an edge on the wire clock, except that "select"
      (chip select going high) sets the FIRST flag and releases the output.
  R2  Memories are synchronous: an address given at edge n returns its data
      after edge n, so it can be used at edge n+1 and never earlier.
      This holds for the program memory too.
  R3  An instruction owns one clock period: its launch edge in the middle
      (outputs change) and its capture edge at the end (inputs are taken).
  R4  Every instruction must survive encoding into 32 bits and back.

Who judges the result: sigrok's own SPI, SPI-flash and JTAG decoders read the
waveforms (--judge DIR, needs sigrok-cli), and zlib computes the Ethernet
checksum.  --break-it changes one field of one program at a time and counts how
many of those wrong programs the tests notice.

What it does NOT show: real delays, glitches, two clocks meeting, or the cost in
silicon.  The end of an RMII frame ("valid" toggling) is modelled from memory and
must be checked against the RMII specification.

Run:  python3 -I k3_dry_run.py [--frames N] [--judge DIR] [--break-it]
"""
import argparse
import os
import random
import re
import subprocess
import zlib
from dataclasses import astuple, dataclass

# ------------------------------------------------------------- instruction ---
# field: (width in bits, allowed names in encoding order)
COND = ["always", "pin", "cnt0", "matchA", "matchB"]    # which test picks a or b
OUT = ["-", "shift", "load", "first"]                   # output shift register
MEM = ["-", "rd_isr", "rd_ptr", "push"]                 # data memory port
PTR = ["-", "inc", "k1", "isr"]                         # data memory pointer
CNT = ["-", "dec", "k0", "imm"]                         # loop counter
LAYOUT = [("a", 8), ("b", 8), ("cond", 3), ("out", 2), ("mem", 2), ("ptr", 2),
          ("cnt", 2), ("shift", 1), ("drive", 1), ("crc", 1), ("flag", 2)]
NAMES = dict(cond=COND, out=OUT, mem=MEM, ptr=PTR, cnt=CNT)
assert sum(w for _, w in LAYOUT) == 32


@dataclass(frozen=True)
class Ins:
    a: int = 0              # next address when the test is true (or "always")
    b: int = 0              # next address when it is false (or a constant)
    cond: str = "always"
    out: str = "-"
    mem: str = "-"
    ptr: str = "-"
    cnt: str = "-"
    shift: int = 0          # take the data pin(s) into the input register
    drive: int = 0          # drive the output pin from this launch edge
    crc: int = 0
    flag: int = 0           # tell the host something (1 = frame finished)


def encode(i):
    word = 0
    for (name, width), value in zip(LAYOUT, astuple(i)):
        value = NAMES[name].index(value) if name in NAMES else value
        assert 0 <= value < (1 << width), (name, value)
        word = (word << width) | value
    return word


def decode(word):
    out = {}
    for name, width in reversed(LAYOUT):
        value = word & ((1 << width) - 1)
        word >>= width
        out[name] = NAMES[name][value] if name in NAMES else value
    return Ins(**out)


def assemble(source, entry):
    """source: {label: (Ins fields with label names in a/b)} -> words, entry word"""
    where = {label: n for n, label in enumerate(source)}
    words = []
    for label, f in source.items():
        f = dict(f)
        for k in ("a", "b"):
            if isinstance(f.get(k), str):
                f[k] = where[f[k]]
        ins = Ins(**f)
        assert decode(encode(ins)) == ins, label                       # rule R4
        words.append(encode(ins))
    return words, words[where[entry]]


# ------------------------------------------------------------------ engine ---
class Engine:
    """One engine.  capture() and launch() are the only things a clock does."""

    def __init__(self, words, entry, dmem, *, bits=1, msb=True, unit=8, k0=0,
                 k1=0, match_a=None, match_b=None, chain=False):
        self.words, self.entry, self.dmem = words, entry, dmem
        self.bits, self.msb, self.unit = bits, msb, unit
        self.k0, self.k1, self.chain = k0, k1, chain   # settings written by the host
        self.match_a, self.match_b = match_a, match_b
        self.first = True                          # set by select, see rule R1
        # Everything else powers up as rubbish and must never matter.
        r = random.getrandbits
        self.ir, self.isr, self.osr, self.rdata = r(32), r(32), r(32), r(32)
        self.cnt, self.ptr, self.osr_n, self.isr_n = r(8), r(24), r(3), r(4)
        self.crc, self.crc_ok, self.crc_n, self.crc_byte = r(32), False, r(2), False
        self.tx, self.oe, self.edges = 0, 0, 0
        self.done = []                             # what the host is told at each frame end
        self.at = None                             # address of the current instruction (for checks)
        assert len(dmem) & (len(dmem) - 1) == 0    # memories come in powers of two

    def deselect(self):                            # no clock edge needed
        self.first, self.oe = True, 0

    def current(self):
        return decode(self.entry if self.first else self.ir)

    def launch(self):                              # mid-period edge
        i = self.current()
        self.oe = i.drive
        self.tx = (self.osr >> (self.unit - 1)) & 1 if self.msb else self.osr & 1

    def capture(self, data, pin):                  # end-of-period edge
        i, old = self.current(), dict(self.__dict__)      # pre-edge values only
        self.edges += 1
        test = {"always": True, "pin": bool(pin), "cnt0": old["cnt"] == 0,
                "matchA": self.match_a and self.match_a(data, pin),
                "matchB": self.match_b and self.match_b(data, pin)}[i.cond]
        nxt = i.a if test else i.b

        # memory port: one access per edge, address from pre-edge registers (R2)
        rdata, last = old["rdata"], len(self.dmem) - 1
        if i.mem == "rd_isr":
            rdata = self.dmem[old["isr"] & last]
        elif i.mem == "rd_ptr":
            rdata = self.dmem[(old["ptr"] >> 2) & last]

        # input register
        taken = old["isr"]
        if i.shift:
            if self.msb:
                taken = ((old["isr"] << self.bits) | data) & 0xFFFFFFFF
            else:
                taken = (old["isr"] >> self.bits) | (data << (32 - self.bits))
            self.isr = taken
        if i.mem == "push":
            self.isr_n = (old["isr_n"] + 1) % (32 // self.bits)
            if self.isr_n == 0:
                self.dmem[(old["ptr"] >> 2) & last] = taken
                self.ptr = old["ptr"] + 4
        else:
            self.isr_n = 0

        # pointer
        if i.ptr == "inc":
            self.ptr = old["ptr"] + 1
        elif i.ptr == "k1":
            self.ptr = self.k1
        elif i.ptr == "isr":
            self.ptr = old["isr"]

        # output register
        def pick(byte):
            if self.unit == 32:
                return old["rdata"]
            return (old["rdata"] >> (8 * (byte & 3))) & 0xFF
        if i.out == "first":                       # the last address bit is on the pin NOW
            byte = ((old["isr"] & 1) << 1) | data
            self.osr, self.osr_n = pick(byte), 0
            self.ptr = ((old["isr"] << 1) | data) & 0xFFFFFF
        elif i.out == "load" or (i.out == "shift" and old["osr_n"] == self.unit - 1
                                 and self.unit == 8):
            self.osr, self.osr_n = pick(old["ptr"]), 0
            self.ptr = old["ptr"] + self.unit // 8
        elif i.out == "shift":
            fill = data if self.chain else 0       # chain: input pin fills the empty end
            self.osr = (old["osr"] << 1 | fill) if self.msb else (old["osr"] >> 1 | fill << 31)
            self.osr_n = old["osr_n"] + 1

        # loop counter
        if i.cnt == "dec":
            self.cnt = (old["cnt"] - 1) & 0xFF
        elif i.cnt == "k0":
            self.cnt = self.k0
        elif i.cnt == "imm":
            assert i.cond == "always"              # b is free only then
            self.cnt = i.b

        # checksum: any 32-bit reflected polynomial, `bits` bits per edge. Judged on whole
        # bytes only, and one edge late: the chip cannot do both in one 50 MHz clock.
        if old["crc_byte"]:
            self.crc_ok = old["crc"] == 0xDEBB20E3
        self.crc_byte = False
        if i.crc:
            c = old["crc"]
            for n in range(self.bits):
                c = (c >> 1) ^ (0xEDB88320 if (c ^ (data >> n)) & 1 else 0)
            self.crc = c
            self.crc_n = (old["crc_n"] + 1) % (8 // self.bits)
            self.crc_byte = self.crc_n == 0
        else:
            self.crc, self.crc_n = 0xFFFFFFFF, 0

        if i.flag == 1:                            # frame over: store the part-filled word
            assert i.mem == "-"                    # the port is free on this edge
            self.dmem[(old["ptr"] >> 2) & last] = old["isr"]
            self.done.append((old["ptr"], old["isr_n"], old["crc_ok"]))
        self.rdata, self.first = rdata, False
        self.ir, self.at = self.words[nxt], nxt    # usable from the next edge on


# ---------------------------------------------------------------- programs ---
def flash_program():
    p = {}
    want = {"R": "00000011", "J": "10011111"}      # 03h read, 9Fh identify
    p["OP"] = dict(cond="pin", a="J1", b="R1")     # tick 1: both opcodes start here
    for n in range(1, 8):                          # ticks 2 to 8: branch on MOSI
        for op, bits in want.items():
            good = {"R": "ADDR", "J": "STREAM"}[op] if n == 7 else f"{op}{n + 1}"
            one = bits[n] == "1"
            p[f"{op}{n}"] = dict(cond="pin", a=good if one else "DEAD",
                                 b="DEAD" if one else good)
    p["R7"].update(cnt="k0")                       # 22 address bits to come
    p["J1"].update(ptr="k1")                       # where the ID bytes live
    p["J6"].update(mem="rd_ptr")                   # read before we are sure ...
    p["J7"].update(out="load")                     # ... so D7 is ready in time
    p["ADDR"] = dict(shift=1, cnt="dec", cond="cnt0", a="A1", b="ADDR")
    p["A1"] = dict(shift=1, mem="rd_isr", a="A0")  # tick 31: word address known
    p["A0"] = dict(out="first", a="GO")            # tick 32: last address bit
    p["GO"] = dict(drive=1, out="shift", ptr="inc", a="STREAM")
    p["STREAM"] = dict(drive=1, out="shift", mem="rd_ptr", a="STREAM")
    p["DEAD"] = dict(a="DEAD")                     # unknown opcode: stay silent
    return p


TAP = {  # IEEE 1149.1 states: (next if TMS=0, next if TMS=1)
    "RESET": ("IDLE", "RESET"), "IDLE": ("IDLE", "SEL_DR"),
    "SEL_DR": ("CAP_DR", "SEL_IR"), "CAP_DR": ("SH_DR", "EX1_DR"),
    "SH_DR": ("SH_DR", "EX1_DR"), "EX1_DR": ("PAU_DR", "UPD_DR"),
    "PAU_DR": ("PAU_DR", "EX2_DR"), "EX2_DR": ("SH_DR", "UPD_DR"),
    "UPD_DR": ("IDLE", "SEL_DR"), "SEL_IR": ("CAP_IR", "RESET"),
    "CAP_IR": ("SH_IR", "EX1_IR"), "SH_IR": ("SH_IR", "EX1_IR"),
    "EX1_IR": ("PAU_IR", "UPD_IR"), "PAU_IR": ("PAU_IR", "EX2_IR"),
    "EX2_IR": ("SH_IR", "UPD_IR"), "UPD_IR": ("IDLE", "SEL_DR")}


def jtag_program():
    """One instruction per TAP state; TMS picks the next one."""
    p = {s: dict(cond="pin", a=one, b=zero) for s, (zero, one) in TAP.items()}
    for s in ("RESET", "UPD_DR", "UPD_IR"):
        p[s].update(ptr="k1")                      # point at the ID code
    p["SEL_DR"].update(mem="rd_ptr")               # every scan passes through here
    for s in ("CAP_DR", "CAP_IR"):
        p[s].update(out="load")
    for s in ("SH_DR", "SH_IR"):
        p[s].update(shift=1, drive=1, out="shift")
    return p


def rmii_program():
    take = dict(shift=1, crc=1, mem="push")
    return {
        "WAIT": dict(ptr="k1", cond="matchA", a="PRE", b="WAIT"),     # 01 with valid
        "PRE": dict(cond="matchB", a="DATA", b="PRE"),                # 11 ends the preamble
        "DATA": dict(take, cond="pin", a="DATA", b="TAIL"),
        "TAIL": dict(take, cond="pin", a="DATA", b="END"),            # valid low twice = over
        "END": dict(flag=1, a="WAIT")}


# ------------------------------------------------------ waveforms (.vcd) ---
class Vcd:
    def __init__(self, path, names):
        self.f, self.last = open(path, "w"), {}
        self.id = {n: chr(33 + k) for k, n in enumerate(names)}
        self.f.write("$timescale 1ns $end\n$scope module top $end\n")
        for n, c in self.id.items():
            self.f.write(f"$var wire 1 {c} {n} $end\n")
        self.f.write("$upscope $end\n$enddefinitions $end\n")

    def put(self, t, **values):
        change = {n: v for n, v in values.items() if self.last.get(n) != v}
        if change:
            self.f.write(f"#{t}\n" + "".join(f"{int(v)}{self.id[n]}\n" for n, v in change.items()))
            self.last.update(change)


# ------------------------------------------------------------------- tests ---
def near_misses(rng):
    """Opcodes wrong in one bit, then bits that would fool a decoder which starts over."""
    for good in ("00000011", "10011111"):
        for wrong in range(1, 8):
            for bait in ("00000011", "10011111", "0000011", "0011111"):
                bits = good[:wrong] + str(1 - int(good[wrong])) + bait
                bits += "".join(rng.choice("01") for _ in range(80 - len(bits)))
                yield int(bits, 2).to_bytes(10, "big")


def test_flash(frames, vcd=None):
    rng = random.Random(1)
    image = bytes(rng.randrange(256) for _ in range(1024))
    ident = bytes([0xEF, 0x40, 0x18, 0x00])
    blob = image + ident
    blob += bytes(2048 - len(blob))                # one 512 x 32 memory
    dmem = [int.from_bytes(blob[k:k + 4], "little") for k in range(0, len(blob), 4)]
    source = flash_program()
    words, entry = assemble(source, "OP")
    e = Engine(words, entry, dmem, k0=21, k1=len(image))
    log = Vcd(os.path.join(vcd, "flash.vcd"), ["cs", "sck", "mosi", "miso"]) if vcd else None
    t, bits_checked, aborted, silent, shown = 0, 0, 0, 0, []

    junk = [bytes([op]) + rng.randbytes(9) for op in range(256)]     # every opcode once,
    junk += [f for _ in range(4) for f in near_misses(rng)]          # then the tricky ones
    junk = [f for f in junk if f[0] not in (3, 0x9F)]
    first_real = len(junk)
    for n in range(first_real + frames):
        kind = "junk" if n < first_real else rng.choices(["read", "id"], [8, 1])[0]
        length = rng.choice([1, 2, 3, 4, 5, 8, 17, 40])
        addr = rng.randrange(len(image) - length)
        if kind == "read":
            head, want = bytes([3]) + addr.to_bytes(3, "big"), image[addr:addr + length]
        elif kind == "id":
            length = 3
            head, want = bytes([0x9F]), ident[:3]
        else:
            head, want = junk[n], None
        total = 8 * (len(head) + length)
        stop = total if kind == "junk" or rng.random() > 0.15 else rng.randrange(1, total)  # CS abort
        aborted += stop < total
        mosi = int.from_bytes(head + bytes(length), "big")
        got = []
        for k in range(stop):                      # the controller, SPI mode 0
            bit = (mosi >> (total - 1 - k)) & 1
            if log and n < first_real + 100:
                log.put(t, cs=0, sck=0, mosi=bit, miso=e.tx if e.oe else 1)
            got.append(e.tx if e.oe else None)     # it samples just before the edge
            e.capture(bit, bit)                    # SCK rises
            if log and n < first_real + 100:
                log.put(t + 10, sck=1)
            e.launch()                             # SCK falls
            t += 20
        if log and n < first_real + 100:
            log.put(t, sck=0, miso=e.tx if e.oe else 1)
            log.put(t + 10, cs=1, miso=1)
            t += 60
            if stop == total and want is not None:
                shown.append((kind, addr, want.hex()))
        e.deselect()
        assert e.oe == 0
        for k, bit in enumerate(got):
            if want is None or k < 8 * len(head):
                assert bit is None, (n, kind, k)
                silent += 1
            else:
                j = k - 8 * len(head)
                assert bit == (want[j // 8] >> (7 - j % 8)) & 1, (n, kind, hex(addr), k)
                bits_checked += 1
    if log:                                        # let the outside decoder finish the last frame
        for k in range(1, 4):
            log.put(t + 1000 * k, mosi=k & 1)
    return dict(instructions=len(source), reads=frames, cut_short=aborted, wrong_opcodes=first_real,
                answer_bits_checked=bits_checked, silent_bits_checked=silent), shown


def test_jtag(rounds, vcd=None):
    rng = random.Random(2)
    idcode = 0x1ACE1F0D                            # bit 0 is 1 by the standard
    memory = [rng.getrandbits(32) for _ in range(16)]
    memory[2] = idcode
    source = jtag_program()
    labels = list(source)
    words, entry = assemble(source, "RESET")
    e = Engine(words, entry, memory, msb=False, unit=32, k1=8, chain=True)
    log, t, walked, ref = None, 0, [], None

    def clock(tms, tdi=0):
        nonlocal t, ref
        seen = e.tx if e.oe else None
        assert ref is None or labels[e.at] == ref, (labels[e.at], ref)
        assert ref is None or (seen is not None) == (ref in ("SH_DR", "SH_IR"))
        if log:
            log.put(t, tck=0, tms=tms, tdi=tdi, tdo=1 if seen is None else seen)
        walked.append((labels[e.at], seen is not None))
        e.capture(tdi, tms)
        if log:
            log.put(t + 10, tck=1)
        e.launch()
        t += 20
        ref = ref and TAP[ref][tms]
        return seen

    def reset():
        nonlocal ref
        for _ in range(5):                         # five edges with TMS high, from anywhere
            clock(1)
        assert labels[e.at] == "RESET"
        ref = "RESET"

    def wake(state):                               # this bus has no select pin, so it wakes up
        nonlocal ref                               # in any state, with rubbish everywhere else
        ref, e.first, e.at, e.ir = None, False, state, words[state]
        e.ptr, e.osr, e.rdata = (rng.getrandbits(32) for _ in range(3))
        reset()

    for n in range(160):
        wake(n % 16)
        clock(0), clock(1), clock(0), clock(0)     # and must still give the right ID code
        assert sum(clock(0) << k for k in range(32)) == idcode
        reset()
    if vcd:                                        # the outside decoder joins here
        log, walked = Vcd(os.path.join(vcd, "jtag.vcd"), ["tck", "tms", "tdi", "tdo"]), []
        reset()
    reads = 0
    for _ in range(rounds):
        for _ in range(rng.randrange(1, 5)):
            clock(0)                               # Run-Test/Idle
        clock(1), clock(0), clock(0)               # Select-DR, Capture-DR, Shift-DR
        sent = rng.getrandbits(64)
        value, cut = 0, rng.randrange(1, 62) if rng.random() < 0.5 else None
        for k in range(64):
            bit = clock(int(k in (63, cut)), (sent >> k) & 1)
            assert bit is not None
            value |= bit << k
            if k == cut:                           # Exit1, Pause, Exit2, Shift again
                for _ in range(rng.randrange(1, 4)):
                    clock(0)
                clock(1), clock(0)
        clock(1)                                   # Exit1-DR to Update-DR
        assert value & 0xFFFFFFFF == idcode, hex(value)      # first our ID code ...
        assert value >> 32 == sent & 0xFFFFFFFF              # ... then what the host pushed in
        assert e.isr == sent >> 32                           # and we kept its last word
        reads += 1
        if rng.random() < 0.3:                     # straight to an instruction scan
            clock(1), clock(1), clock(0), clock(0)
            two = rng.randrange(4)
            assert (clock(0, two & 1), clock(1, two >> 1)) == (1, 0)   # 1, 0 by the standard
            assert e.isr >> 30 == two
            clock(1)
        clock(0)
        if rng.random() < 0.2:                     # wander anywhere, then reset
            for _ in range(rng.randrange(1, 100)):
                clock(rng.randrange(2), rng.randrange(2))
            reset()
    return dict(instructions=len(source), id_reads_checked=reads, clocks=e.edges), walked


def test_rmii(frames):
    rng = random.Random(3)
    source = rmii_program()
    words, entry = assemble(source, "WAIT")
    dmem = [0] * 512                               # 2 KB, one full frame
    e = Engine(words, entry, dmem, bits=2, msb=False, k1=0,
               match_a=lambda d, dv: dv and d == 1, match_b=lambda d, dv: d == 3)
    good = bad = 0
    for n in range(frames):
        body = rng.randbytes(rng.choice([60, 61, 62, 63, 64, 300, 1514]))
        sent = bytearray(body + zlib.crc32(body).to_bytes(4, "little"))
        broken = rng.random() < 0.2
        if broken:
            sent[rng.randrange(len(sent))] ^= 1 << rng.randrange(8)
        def quiet():
            return [(rng.randrange(4), 0) for _ in range(rng.randrange(12, 60))]    # valid is low
        wire = quiet()
        if rng.random() < 0.3:                                       # a false carrier: 10 while valid
            wire += [(2, 1)] * rng.randrange(1, 30) + quiet()
        wire += [(0, 1)] * rng.randrange(0, 12)                      # valid rises before the data
        wire += [(1, 1)] * rng.randrange(8, 32) + [(3, 1)]           # preamble may lose bits
        data = [((b >> s) & 3, 1) for b in sent for s in (0, 2, 4, 6)]
        for k in range(rng.choice([0, 0, 2, 4, 8])):                 # late nibbles: valid low, high
            data[-2 - 2 * k] = (data[-2 - 2 * k][0], 0)
        e.done.clear()
        for d, dv in wire + data + [(0, 0)] * 4:
            e.capture(d, dv)
            e.launch()
        assert len(e.done) == 1, n                 # one report per frame, none for noise
        ptr, part, ok = e.done[0]                  # from here on: the host's software
        count = (16 * (ptr // 4) + part - 2) // 4  # two silent dibits were taken too
        memory = list(dmem)
        if part:
            memory[ptr // 4] >>= 32 - 2 * part
        got = b"".join(w.to_bytes(4, "little") for w in memory)[:count]
        assert got == bytes(sent), (n, count, len(sent))
        assert ok == (not broken), n
        good += not broken
        bad += broken
    return dict(instructions=len(source), good_frames=good, corrupted_frames_caught=bad, clocks=e.edges)


# ---------------------------------------------------------- outside judge ---
def judge(folder, shown, walked):
    """Compare what the model says it did with what sigrok sees on the wires."""
    def sigrok(name, *args):
        cmd = ["sigrok-cli", "-i", os.path.join(folder, name), "-I", "vcd", *args]
        return subprocess.run(cmd, capture_output=True, text=True, check=True).stdout.splitlines()

    seen = set()
    for line in sigrok("flash.vcd", "-P", "spi:clk=sck:mosi=mosi:miso=miso:cs=cs,"
                       "spiflash:chip=winbond_w25q80dv", "-A", "spiflash"):
        m = re.search(r"Read data \(addr 0x([0-9a-f]+), \d+ bytes\): (.*)", line)
        if m:
            seen.add((int(m[1], 16), m[2].replace(" ", "")))
    reads = [(addr, data) for kind, addr, data in shown if kind == "read"]
    print(f"sigrok, flash : {sum(r in seen for r in reads)} of {len(reads)} reads have the same address and data")

    full = {"RESET": "TEST-LOGIC-RESET", "IDLE": "RUN-TEST/IDLE", "SEL": "SELECT", "CAP": "CAPTURE",
            "SH": "SHIFT", "EX1": "EXIT1", "PAU": "PAUSE", "EX2": "EXIT2", "UPD": "UPDATE"}
    long = {}
    for state in TAP:
        head, _, reg = state.partition("_")
        long[full[head] + (f"-{reg}" if reg else "") + ("-SCAN" if head == "SEL" else "")] = state
    states = [long[x] for x in (line.split(": ", 1)[1] for line in sigrok(
        "jtag.vcd", "-P", "jtag:tck=tck:tms=tms:tdi=tdi:tdo=tdo", "-A", "jtag")) if x in long]
    mine = [state for state, _ in walked]
    skip = next(k for k in range(4) if mine[8:60] == states[8 - k:60 - k])      # line the lists up
    pairs = list(zip(mine[8:], states[8 - skip:]))
    print(f"sigrok, JTAG  : {sum(a == b for a, b in pairs)} of {len(pairs)} clock edges are in the same state;"
          f" {len(set(mine))} of 16 states visited")


def break_it():
    """Change one field of one program at a time.  A good test notices."""
    caught, missed = 0, []
    for name, run in (("flash_program", lambda: test_flash(150)), ("jtag_program", lambda: test_jtag(300)),
                      ("rmii_program", lambda: test_rmii(60))):
        make = globals()[name]
        good = make()
        for label, fields in good.items():
            for field, old in fields.items():
                pool = list(good) if field in ("a", "b") else NAMES.get(field, [0, 1])
                for new in [v for v in pool if v != old][:3 if field in ("a", "b") else None]:
                    wrong = {k: dict(v) for k, v in good.items()}
                    wrong[label][field] = new
                    globals()[name] = lambda: wrong
                    try:
                        run()
                        missed.append((name, label, field, old, new))
                    except (AssertionError, IndexError, TypeError):
                        caught += 1
        globals()[name] = make
    print(f"break-it      : {caught} of {caught + len(missed)} wrong programs noticed; not noticed:")
    for m in missed:
        print("               ", *m)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--frames", type=int, default=5000)
    ap.add_argument("--judge", metavar="DIR")
    ap.add_argument("--break-it", action="store_true")
    a = ap.parse_args()
    if a.judge:
        os.makedirs(a.judge, exist_ok=True)
    flash, shown = test_flash(a.frames, a.judge)
    jtag, walked = test_jtag(a.frames, a.judge)
    print("SPI flash     :", flash)
    print("JTAG          :", jtag)
    print("RMII          :", test_rmii(max(50, a.frames // 20)))
    if a.judge:
        judge(a.judge, shown, walked)
    if a.break_it:
        break_it()

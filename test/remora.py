# SPDX-License-Identifier: Apache-2.0
"""Drives the chip through its pins only: host link, SPI controller, JTAG host, RMII."""
import os
import sys

from cocotb.triggers import Timer

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "model"))
import engine_model as model  # noqa: E402

CLK_PS = 16600
TWO_BIT, MSB, WORD, CHAIN, PIN_CTL, FRAMED, INVERT = 1, 2, 4, 8, 16, 64, 128


async def ps(t):
    await Timer(int(t), unit="ps")


class Pins:
    """ui_in is one 8-bit value, so keep a shadow copy of it."""

    def __init__(self, dut):
        self.dut, self.v = dut, 0b0010_0001          # both chip selects inactive
        dut.ui_in.value = self.v

    def put(self, **pins):
        where = dict(hcs=0, hsck=1, hmosi=2, clock=4, ctl=5, d0=6, d1=7)
        for name, bit in pins.items():
            self.v = self.v & ~(1 << where[name]) | (int(bool(bit)) << where[name])
        self.dut.ui_in.value = self.v

    def out(self):
        """What the other side sees on uio[0]: 0, 1, or None when nobody drives it."""
        oe, tx = self.dut.uio_oe.value, self.dut.uio_out.value
        assert oe.is_resolvable, f"output enable is unknown: {oe}"
        if not int(oe) & 1:
            return None
        assert str(tx[0]) in "01", "driving an unknown value"
        return int(tx[0])


class Host:
    def __init__(self, dut, pins, half_ps=4 * CLK_PS):
        self.dut, self.pins, self.half = dut, pins, half_ps

    async def frame(self, op, addr=0, data=0, bits=48):
        out, word = 0, (op << 40) | (addr << 32) | (data & 0xFFFFFFFF)
        self.pins.put(hcs=0)
        await ps(self.half)
        for k in range(bits):
            self.pins.put(hmosi=(word >> (47 - k)) & 1)
            await ps(self.half)
            out = (out << 1) | int(self.dut.uo_out.value[3])
            self.pins.put(hsck=1)
            await ps(self.half)
            self.pins.put(hsck=0)
        await ps(self.half)
        self.pins.put(hcs=1)
        await ps(2 * self.half)
        return out

    async def status(self):
        s = await self.frame(0)
        return dict(busy=s >> 47 & 1, pending=s >> 46 & 1, on_pin=s >> 45 & 1, exec=s >> 44 & 1,
                    done=s >> 43 & 1, ok=s >> 42 & 1, word=s & 0xFFFFFFFF)

    async def load(self, op, words, base=0):
        for n, w in enumerate(words):
            await self.frame(op, base + n, w)
        assert not (await self.status())["pending"]

    async def read(self, addr):
        await self.frame(3, addr)
        await self.frame(6, 0, 0)
        s = await self.status()
        assert not s["pending"]
        return s["word"]

    async def setup(self, source, entry, mode, k0=0, k1=0, match_a=0, match_b=0, poly=0, residue=0):
        words, first = model.assemble(source, entry)
        await self.load(1, words)
        for n, v in enumerate([first, (k1 << 8) | k0, mode | match_a << 8 | match_b << 14, poly, residue]):
            await self.frame(4, n, v)

    async def control(self, pin=0, run=0, force=0, wait=True):
        await self.frame(5, 0, pin | run << 1 | force << 2)
        for _ in range(50 if wait else 0):
            s = await self.status()
            if not s["busy"]:
                return s
        assert not wait, "the clock switch never finished"


async def reset(dut):
    pins = Pins(dut)
    dut.ena.value, dut.uio_in.value, dut.rst_n.value = 1, 0, 0
    await ps(3.3 * CLK_PS)
    assert int(dut.uio_oe.value) == 0
    dut.rst_n.value = 1
    await ps(20 * CLK_PS)
    return pins, Host(dut, pins)


async def spi_frame(pins, data, half, stop=None, cpol=0, setup=None):
    """An SPI controller, mode 0 or 3. Returns what it saw before each capture edge."""
    bits = [(b >> (7 - k)) & 1 for b in data for k in range(8)][:stop]
    seen = []
    pins.put(ctl=0)
    await ps(setup or half)
    for n, bit in enumerate(bits):
        if cpol:
            pins.put(clock=0, d0=bit)                # mode 3: falls first, then captures
            await ps(half)
        else:
            pins.put(d0=bit)
            await ps(half)
        seen.append(pins.out())
        pins.put(clock=1)
        await ps(half)
        if not cpol:
            pins.put(clock=0)
    if not cpol:
        await ps(half)
    pins.put(ctl=1)
    await ps(half)
    assert pins.out() is None, "output still driven after chip select"
    return seen

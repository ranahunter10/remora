# SPDX-License-Identifier: Apache-2.0
"""Spike S7: the engine runs on a pin's clock, checked through the chip's pins.

The programs and their expected answers come from model/engine_model.py. Where a
test says "random period", the pin's clock has no relation to the chip clock.
GL_TEST runs a shorter version of the same tests on the gate-level netlist.
"""
import os
import random
import zlib

import cocotb
from cocotb.clock import Clock

from remora import (CHAIN, CLK_PS, FRAMED, MSB, PIN_CTL, TWO_BIT, WORD, model, ps, reset, spi_frame)

QUICK = os.environ.get("GATES") == "yes"
SEED = int(os.environ.get("SEED", "1"))
FASTEST = int(os.environ.get("PIN_HALF_PS", "10000"))     # 50 MHz unless told otherwise
IDENT = bytes([0xEF, 0x40, 0x18, 0x00])


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_PS, unit="ps").start())
    return await reset(dut)


async def flash_target(dut, rng):
    pins, host = await start(dut)
    image = rng.randbytes(1020) + IDENT
    await host.load(2, [int.from_bytes(image[k:k + 4], "little") for k in range(0, 1024, 4)])
    await host.setup(model.flash_program(), "OP", MSB | FRAMED, k0=21, k1=1020)
    return pins, host, image


def expect(data, image):
    """The bits a flash chip must send for this frame: None while it must stay silent."""
    want = [None] * (8 * len(data))
    if data[0] == 3 and len(data) > 4:
        a = int.from_bytes(data[1:4], "big")
        body, head = bytes(image[(a + k) % 1024] for k in range(len(data) - 4)), 32
    elif data[0] == 0x9F:
        body, head = bytes(image[(1020 + k) % 1024] for k in range(len(data) - 1)), 8
    else:
        return want
    want[head:] = [(b >> (7 - k)) & 1 for b in body for k in range(8)]
    return want


def random_frame(rng):
    kind = rng.random()
    if kind < 0.7:
        return bytes([3]) + rng.randrange(1000).to_bytes(3, "big") + bytes(rng.choice([1, 2, 3, 5, 9]))
    if kind < 0.8:
        return bytes([0x9F, 0, 0, 0])
    return rng.choice(list(model.near_misses(rng)))


@cocotb.test()
async def flash_reads_at_any_clock(dut):
    """SPI modes 0 and 3, from slow to the fastest clock, with frames cut short."""
    rng = random.Random(SEED)
    pins, host, image = await flash_target(dut, rng)
    s = await host.control(pin=1, run=1)
    assert s["on_pin"] and s["exec"]
    for n in range(40 if QUICK else 400):
        half = rng.choice([FASTEST, FASTEST, rng.randrange(FASTEST, 40000), 300000 if n % 40 == 0 else FASTEST])
        data = random_frame(rng)
        stop = rng.randrange(1, 8 * len(data)) if rng.random() < 0.15 else None
        cpol = rng.randrange(2)
        pins.put(clock=cpol)
        await ps(half)
        seen = await spi_frame(pins, data, half, stop, cpol)
        assert seen == expect(data, image)[:len(seen)], (n, data.hex(), half, cpol)
        await ps(rng.randrange(0, 60000))
    s = await host.control(pin=0, run=0)                  # back, and the memory is intact
    assert not s["on_pin"] and not s["exec"]
    for a in (0, 77, 255):
        assert await host.read(a) == int.from_bytes(image[4 * a:4 * a + 4], "little")


@cocotb.test()
async def switching_during_live_traffic(dut):
    """The host starts and stops the engine while the bus is busy. Every frame must be
    answered completely or not at all, never in part."""
    rng = random.Random(SEED + 1)
    pins, host, image = await flash_target(dut, rng)
    answered, ignored, stop = 0, 0, False

    async def controller():
        nonlocal answered, ignored
        while not stop:
            data = bytes([3]) + rng.randrange(1000).to_bytes(3, "big") + bytes(3)
            seen = await spi_frame(pins, data, rng.randrange(FASTEST, 25000))
            if any(b is not None for b in seen):
                assert seen == expect(data, image), data.hex()
                answered += 1
            else:
                ignored += 1
            await ps(rng.choice([25000, 100000, 1000000]))

    task = cocotb.start_soon(controller())
    for _ in range(4 if QUICK else 25):
        await host.control(pin=1, run=1)
        await ps(rng.randrange(1, 9000000))
        await host.control(pin=0, run=0)
        await ps(rng.randrange(1, 3000000))
    stop = True
    await task
    dut._log.info(f"answered {answered} frames, ignored {ignored}")
    assert answered > 5 and ignored > 5


@cocotb.test()
async def recovers_when_the_pin_clock_dies(dut):
    """The clock stops for good in the middle of a frame. The host must get the engine back."""
    rng = random.Random(SEED + 2)
    pins, host, image = await flash_target(dut, rng)
    for level in (0, 1):
        await host.control(pin=1, run=1)
        data = bytes([3, 0, 0, 5, 0, 0])
        for k in range(20):                               # 20 clocks, then silence
            pins.put(ctl=0, d0=(data[k // 8] >> (7 - k % 8)) & 1)
            await ps(20000)
            pins.put(clock=1)
            await ps(20000)
            if k < 19 or not level:
                pins.put(clock=0)
        await host.control(pin=0, run=0, wait=False)
        s = await host.status()
        assert s["busy"] and s["on_pin"], "still waiting, because chip select is active"
        await host.control(pin=0, run=0, force=1, wait=False)
        await ps(60 * CLK_PS)
        await host.control(pin=0, run=0)
        s = await host.status()
        assert not s["on_pin"] and not s["exec"]
        pins.put(ctl=1, clock=0)
        assert await host.read(9) == int.from_bytes(image[36:40], "little")
        await host.control(pin=1, run=1)                  # and it works again
        seen = await spi_frame(pins, data, FASTEST)
        assert seen == expect(data, image)
        await host.control(pin=0, run=0)


@cocotb.test()
async def jtag_target_on_tck(dut):
    """A free-running clock with no select pin. All 16 TAP states; the ID code; data through."""
    rng = random.Random(SEED + 3)
    pins, host = await start(dut)
    idcode = 0x1ACE1F0D
    await host.load(2, [rng.getrandbits(32), rng.getrandbits(32), idcode, rng.getrandbits(32)])
    await host.setup(model.jtag_program(), "RESET", WORD | CHAIN | PIN_CTL, k1=8)
    pins.put(ctl=1)
    await host.control(pin=1, run=1, wait=False)          # finishes once TCK has run
    state, visited = None, set()

    async def clock(tms, tdi=0):
        nonlocal state
        half = rng.choice([FASTEST, FASTEST, rng.randrange(FASTEST, 40000)])
        pins.put(clock=0, ctl=tms, d0=tdi)
        await ps(half)
        seen = pins.out()
        if state:
            assert (seen is not None) == (state in ("SH_DR", "SH_IR")), state
            visited.add(state)
            state = model.TAP[state][tms]
        pins.put(clock=1)
        await ps(half)
        return seen

    for _ in range(8):                                    # two edges open the gate, five reset
        await clock(1)
    state = "RESET"
    for _ in range(10 if QUICK else 60):
        for tms in (0, 1, 0, 0):
            await clock(tms)
        sent, value = rng.getrandbits(64), 0
        cut = rng.randrange(1, 62) if rng.random() < 0.5 else None
        for k in range(64):
            value |= await clock(k in (63, cut), (sent >> k) & 1) << k
            if k == cut:
                for tms in [0] * rng.randrange(1, 4) + [1, 0]:
                    await clock(tms)
        assert value == idcode | (sent & 0xFFFFFFFF) << 32
        for _ in range(rng.randrange(40)):
            await clock(rng.randrange(2), rng.randrange(2))
        for _ in range(5):
            await clock(1)
    assert QUICK or len(visited) == 16
    assert (await host.control(pin=1, run=1))["on_pin"]


@cocotb.test()
async def ethernet_receive_on_ref_clk(dut):
    """RMII at two bits per edge, with the clock always running. zlib judges the checksum."""
    rng = random.Random(SEED + 4)
    pins, host = await start(dut)
    await host.setup(model.rmii_program(), "WAIT", TWO_BIT | PIN_CTL, k1=0, match_a=0b111_101,
                     match_b=0b011_011, poly=0xEDB88320, residue=0xDEBB20E3)
    queue, sending = [], True

    async def phy():                                      # data changes 3 ns after the rising edge
        while sending or queue:
            d, dv = queue.pop(0) if queue else (rng.randrange(4), 0)
            await ps(3000)
            pins.put(d0=d & 1, d1=d >> 1, ctl=dv)
            await ps(FASTEST - 3000)
            pins.put(clock=0)
            await ps(FASTEST)
            pins.put(clock=1)

    task = cocotb.start_soon(phy())
    await host.control(pin=1, run=1)
    await host.frame(6, 0, 1)                             # show frame reports
    toggle = (await host.status())["done"]
    for n in range(3 if QUICK else 25):
        body = rng.randbytes(rng.choice([60, 61, 62, 63, 64, 300, 900]))
        sent = bytearray(body + zlib.crc32(body).to_bytes(4, "little"))
        broken = rng.random() < 0.3
        if broken:
            sent[rng.randrange(len(sent))] ^= 1 << rng.randrange(8)
        wire = [(0, 1)] * rng.randrange(0, 9) + [(1, 1)] * rng.randrange(8, 32) + [(3, 1)]
        data = [((b >> s) & 3, 1) for b in sent for s in (0, 2, 4, 6)]
        for k in range(rng.choice([0, 0, 2, 4])):
            data[-2 - 2 * k] = (data[-2 - 2 * k][0], 0)
        queue.extend(wire + data + [(0, 0)] * 4)
        while queue:
            await ps(200000)
        s = await host.status()
        assert s["done"] != toggle, "no frame report"
        toggle = s["done"]
        ptr, part = s["word"] & 0xFFF, s["word"] >> 12 & 31
        count = (16 * (ptr // 4) + part - 2) // 4
        assert count == len(sent) and s["ok"] == (not broken), (n, count, len(sent), broken)
        last = (ptr, part, bytes(sent), count)
    assert not (await host.control(pin=0, run=0))["on_pin"]   # needs REF_CLK, which still runs
    sending = False
    await task                                            # now look into the memory
    ptr, part, sent, count = last
    words = [await host.read(n) for n in range(ptr // 4 + 1)]
    if part:
        words[ptr // 4] >>= 32 - 2 * part
    assert b"".join(w.to_bytes(4, "little") for w in words)[:count] == sent


@cocotb.test()
async def host_ignores_frames_of_the_wrong_length(dut):
    """Only a frame of exactly 48 bits may do anything. Worst case on purpose: each bad frame
    leaves a perfectly good "write data" command in the shift register."""
    pins, host = await start(dut)
    await host.load(2, [0x12345678])
    good = 2 << 40 | 0xFFFFFFFF                           # write 0xFFFFFFFF to data word 0

    async def send(value, bits):
        pins.put(hcs=0)
        await ps(host.half)
        for k in range(bits):
            pins.put(hmosi=(value >> (bits - 1 - k)) & 1)
            await ps(host.half)
            pins.put(hsck=1)
            await ps(host.half)
            pins.put(hsck=0)
        await ps(host.half)
        pins.put(hcs=1)
        await ps(2 * host.half)

    for bits in (0, 1, 7, 16, 40, 47, 49, 56, 63, 64, 96, 112):
        await host.frame(0, 0, good >> bits if bits < 48 else 0)      # what is left from before
        await send(good & ((1 << bits) - 1), bits)
        assert await host.read(0) == 0x12345678, f"a frame of {bits} bits was obeyed"
    await send(good, 48)
    assert await host.read(0) == 0xFFFFFFFF

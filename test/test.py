# SPDX-License-Identifier: Apache-2.0
"""Spike S1: the placeholder adds its two input buses, two clocks later."""
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer


@cocotb.test()
async def adds_with_two_cycles_of_latency(dut):
    cocotb.start_soon(Clock(dut.clk, 16600, unit="ps").start())
    dut.ena.value = 1
    dut.ui_in.value = 0xFF
    dut.uio_in.value = 0xFF
    dut.rst_n.value = 0
    await Timer(5, unit="ns")
    assert dut.uo_out.value == 0, "reset must work before the first clock edge"
    await ClockCycles(dut.clk, 4)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    rng, expected = random.Random(1), []
    for _ in range(500):
        await FallingEdge(dut.clk)
        if len(expected) >= 2:
            assert dut.uo_out.value == expected[-2]
        a, b = rng.randrange(256), rng.randrange(256)
        dut.ui_in.value, dut.uio_in.value = a, b
        expected.append((a + b) & 0xFF)
    assert dut.uio_oe.value == 0

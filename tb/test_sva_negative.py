"""Breaks the start handshake on purpose: the SVA checker must stop the simulation.

Run only by tests/test_rtl.py::test_assertions_fire, which expects this test to fail.
"""

from __future__ import annotations

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer


@cocotb.test()
async def start_while_busy(dut):
    for name in ("a_we", "a_waddr", "a_wdata", "w_we", "w_waddr", "w_wdata",
                 "start", "m", "k", "n", "stall"):
        getattr(dut, name).value = 0
    dut.rst_n.value = 0
    # Reset settles before the first clock edge of this test.
    await Timer(1, units="ns")
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    dut.m.value, dut.k.value, dut.n.value = 8, 8, 8
    dut.start.value = 1  # accepted
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)  # still high while the engine is busy: illegal
    dut.start.value = 0
    await ClockCycles(dut.clk, 5)

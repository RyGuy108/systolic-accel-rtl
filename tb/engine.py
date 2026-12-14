"""Driver for rtl/matmul_engine.sv shared by the engine tests."""

from __future__ import annotations

import random
from dataclasses import dataclass, field

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

from models import DIM, pack, unpack

IN_W, ACC_W = 8, 32


@dataclass
class Result:
    rows: dict = field(default_factory=dict)  # row index -> list of n ints
    busy_cycles: int = 0
    stall_cycles: int = 0  # cycles the engine was busy and stalled
    cycles: int = 0  # from start until done


class Engine:
    def __init__(self, dut):
        self.dut = dut

    async def start_clock_and_reset(self):
        dut = self.dut
        for name in ("a_we", "a_waddr", "a_wdata", "w_we", "w_waddr", "w_wdata",
                     "start", "m", "k", "n", "stall"):
            getattr(dut, name).value = 0
        dut.rst_n.value = 0
        # Reset settles before the first clock edge of this test.
        await Timer(1, units="ns")
        cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.rst_n.value = 1

    async def write_inputs(self, a, w):
        """Fill the A buffer with rows of A and the W buffer with the 8x8 tile."""
        dut = self.dut
        for i, row in enumerate(a):
            dut.a_we.value = 1
            dut.a_waddr.value = i
            dut.a_wdata.value = pack(list(row) + [0] * (DIM - len(row)), IN_W)
            dut.w_we.value = 0
            if i < len(w):
                dut.w_we.value = 1
                dut.w_waddr.value = i
                dut.w_wdata.value = pack(w[i], IN_W)
            await FallingEdge(dut.clk)
        for i in range(len(a), len(w)):
            dut.a_we.value = 0
            dut.w_we.value = 1
            dut.w_waddr.value = i
            dut.w_wdata.value = pack(w[i], IN_W)
            await FallingEdge(dut.clk)
        dut.a_we.value = 0
        dut.w_we.value = 0

    async def run(self, m: int, k: int, n: int, stall_prob: float = 0.0,
                  rng: random.Random | None = None, max_cycles: int = 10_000) -> Result:
        """Start one matmul (we are at a falling edge, engine idle) and collect C."""
        dut = self.dut
        rng = rng or random.Random(0)
        res = Result()
        dut.m.value, dut.k.value, dut.n.value = m, k, n
        dut.start.value = 1
        await ReadOnly()
        assert dut.ready.value == 1, "engine not ready at start"
        await FallingEdge(dut.clk)
        dut.start.value = 0
        while True:
            stall = int(rng.random() < stall_prob)
            dut.stall.value = stall
            await ReadOnly()
            res.cycles += 1
            if dut.busy.value:
                res.busy_cycles += 1
                res.stall_cycles += stall
            if dut.c_valid.value:
                idx = int(dut.c_index.value)
                assert idx not in res.rows, f"row {idx} written twice"
                row = unpack(int(dut.c_row.value), DIM, ACC_W)
                assert all(v == 0 for v in row[n:]), f"row {idx} has data past n: {row}"
                res.rows[idx] = row[:n]
            if dut.done.value:
                break
            assert res.cycles < max_cycles, "engine never finished"
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.stall.value = 0
        return res

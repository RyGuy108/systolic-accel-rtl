"""Two-clock test of rtl/async_fifo.sv: unrelated clocks, random traffic, every word
must come out once, in order, and the flags must never let a side overrun."""

from __future__ import annotations

import random
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

WORDS = 3000


async def run_case(dut, wperiod_ps: int, rperiod_ps: int, w_rate: float, r_rate: float,
                   seed: int):
    rng = random.Random(seed)
    width = len(dut.w_data)
    sent: deque = deque()
    stats = dict(full=0, empty=0, written=0, read=0)

    dut.w_en.value = 0
    dut.r_en.value = 0
    dut.w_data.value = 0
    dut.wrst_n.value = 0
    dut.rrst_n.value = 0
    await Timer(1, units="ns")
    wclk = cocotb.start_soon(Clock(dut.wclk, wperiod_ps, units="ps").start())
    # Start the read clock at an odd offset so the edges drift past each other.
    await Timer(rng.randint(1, rperiod_ps), units="ps")
    rclk = cocotb.start_soon(Clock(dut.rclk, rperiod_ps, units="ps").start())
    for _ in range(3):
        await RisingEdge(dut.wclk)
        await RisingEdge(dut.rclk)
    await FallingEdge(dut.wclk)
    dut.wrst_n.value = 1
    await FallingEdge(dut.rclk)
    dut.rrst_n.value = 1

    async def writer():
        while stats["written"] < WORDS:
            await FallingEdge(dut.wclk)
            await ReadOnly()
            full = int(dut.w_full.value)
            await Timer(1, units="ps")
            stats["full"] += full
            if not full and rng.random() < w_rate:
                word = rng.getrandbits(width)
                dut.w_en.value = 1
                dut.w_data.value = word
                sent.append(word)
                stats["written"] += 1
            else:
                dut.w_en.value = 0
        await FallingEdge(dut.wclk)
        dut.w_en.value = 0

    async def reader():
        pause = 0
        while stats["read"] < WORDS:
            await FallingEdge(dut.rclk)
            await ReadOnly()
            empty = int(dut.r_empty.value)
            data = int(dut.r_data.value) if not empty else None
            await Timer(1, units="ps")
            stats["empty"] += empty
            # Now and then the array side stops reading for a while (a long matmul),
            # so the FIFO fills even when the read clock is faster.
            if pause == 0 and rng.random() < 0.01:
                pause = rng.randint(20, 60)
            pause = max(0, pause - 1)
            if not empty and not pause and rng.random() < r_rate:
                assert sent, "read side shows data that was never written"
                want = sent.popleft()
                assert data == want, f"word {stats['read']}: got {data:#x}, want {want:#x}"
                dut.r_en.value = 1
                stats["read"] += 1
            else:
                dut.r_en.value = 0
        await FallingEdge(dut.rclk)
        dut.r_en.value = 0

    w = cocotb.start_soon(writer())
    r = cocotb.start_soon(reader())
    await w
    await r
    assert not sent, f"{len(sent)} words never came out"
    # Let the last read settle, then the FIFO must report empty.
    for _ in range(4):
        await RisingEdge(dut.rclk)
    assert dut.r_empty.value == 1
    wclk.kill()
    rclk.kill()
    dut._log.info("wclk %d ps, rclk %d ps: %d words, full on %d write cycles, "
                  "empty on %d read cycles", wperiod_ps, rperiod_ps, WORDS,
                  stats["full"], stats["empty"])
    assert stats["full"] > 0 and stats["empty"] > 0, "traffic never filled or drained the FIFO"
    await Timer(5, units="ns")


@cocotb.test()
async def fast_write_slow_read(dut):
    await run_case(dut, 4000, 10300, w_rate=0.9, r_rate=0.8, seed=1)


@cocotb.test()
async def slow_write_fast_read(dut):
    await run_case(dut, 9700, 3100, w_rate=0.7, r_rate=0.9, seed=2)


@cocotb.test()
async def near_equal_clocks(dut):
    # Periods 0.12% apart: the edges slide slowly past each other, including through
    # the cases where they almost coincide.
    await run_case(dut, 5000, 5006, w_rate=0.6, r_rate=0.6, seed=3)


@cocotb.test()
async def bursty_traffic(dut):
    await run_case(dut, 6100, 6700, w_rate=0.5, r_rate=0.5, seed=4)

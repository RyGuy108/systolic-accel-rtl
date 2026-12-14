"""Matmul engine against the C++ simulator's answers and cycle counts."""

from __future__ import annotations

import json
import random
from pathlib import Path

import cocotb

from engine import Engine
from models import matmul_busy_cycles, matmul_reference

GOLDEN = Path(__file__).resolve().parents[1] / "tests" / "golden" / "matmul.json"


def golden_cases():
    return json.loads(GOLDEN.read_text())["cases"]


def check_rows(res, want, label):
    assert sorted(res.rows) == list(range(len(want))), f"{label}: rows {sorted(res.rows)}"
    for i, row in enumerate(want):
        assert res.rows[i] == row, f"{label}: row {i} got {res.rows[i]} want {row}"


@cocotb.test()
async def golden_results_and_cycles(dut):
    """Every simulator case: same C, and the same matrix-unit busy cycles."""
    eng = Engine(dut)
    await eng.start_clock_and_reset()
    for case in golden_cases():
        await eng.write_inputs(case["a"], case["w"])
        res = await eng.run(case["m"], case["k"], case["n"])
        check_rows(res, case["c"], case["name"])
        assert case["matrix_bank_stalls"] == 0
        assert res.busy_cycles == case["matrix_busy"], (
            f"{case['name']}: RTL busy {res.busy_cycles} cycles, simulator {case['matrix_busy']}"
        )
        dut._log.info("%-16s busy %3d cycles (simulator %3d)", case["name"],
                      res.busy_cycles, case["matrix_busy"])


@cocotb.test()
async def golden_with_stalls(dut):
    """Random stalls change only the timing: busy = simulator cycles + stall cycles."""
    eng = Engine(dut)
    await eng.start_clock_and_reset()
    rng = random.Random(7)
    for case in golden_cases():
        await eng.write_inputs(case["a"], case["w"])
        res = await eng.run(case["m"], case["k"], case["n"], stall_prob=0.3, rng=rng)
        check_rows(res, case["c"], case["name"])
        assert res.stall_cycles > 0
        assert res.busy_cycles == case["matrix_busy"] + res.stall_cycles


@cocotb.test()
async def random_shapes(dut):
    """200 random shapes and values against the Python reference."""
    eng = Engine(dut)
    await eng.start_clock_and_reset()
    rng = random.Random(cocotb.RANDOM_SEED)
    for _ in range(200):
        m, k, n = rng.randint(1, 48), rng.randint(1, 8), rng.randint(1, 8)
        a = [[rng.randint(-128, 127) for _ in range(k)] for _ in range(m)]
        w = [[rng.randint(-128, 127) for _ in range(8)] for _ in range(8)]
        await eng.write_inputs(a, w)
        res = await eng.run(m, k, n, stall_prob=rng.choice([0.0, 0.1]), rng=rng)
        check_rows(res, matmul_reference(a, w, k, n), f"m={m} k={k} n={n}")
        assert res.busy_cycles == matmul_busy_cycles(m, res.stall_cycles)

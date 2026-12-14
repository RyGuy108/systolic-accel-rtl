"""Builds each design with Verilator and runs its cocotb tests (pytest entry point)."""

from __future__ import annotations

import os
import sys
import warnings
from pathlib import Path

warnings.filterwarnings("ignore", message="Python runners")

from cocotb.runner import get_results, get_runner  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
RTL = ROOT / "rtl"
TB = ROOT / "tb"


def run(top: str, sources: list[str], test_module: str, parameters=None, extra_env=None):
    runner = get_runner("verilator")
    build_dir = ROOT / "sim_build" / f"{top}_{test_module}"
    runner.build(
        hdl_toplevel=top,
        verilog_sources=[RTL / s for s in sources],
        parameters=parameters or {},
        build_dir=build_dir,
        build_args=["-Wall", "--assert"],
        timescale=("1ns", "1ps"),
        always=True,
    )
    # The runner passes this process's sys.path to the simulator, which imports tb/.
    if str(TB) not in sys.path:
        sys.path.insert(0, str(TB))
    results = runner.test(
        hdl_toplevel=top,
        test_module=test_module,
        build_dir=build_dir,
        test_dir=build_dir,
        seed=int(os.environ.get("SEED", "1")),
        extra_env=extra_env or {},
    )
    total, failed = get_results(results)
    assert total > 0 and failed == 0, f"{failed} of {total} cocotb tests failed"


def test_mac():
    run("mac", ["mac.sv"], "test_mac")


ENGINE_SOURCES = ["mac.sv", "systolic_array.sv", "matmul_engine.sv"]


def test_matmul_engine():
    run("matmul_engine", ENGINE_SOURCES, "test_matmul")


def test_matmul_random():
    run("matmul_engine", ENGINE_SOURCES, "test_random")

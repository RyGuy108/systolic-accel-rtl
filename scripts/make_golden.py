#!/usr/bin/env python3
"""Run matmul cases through the C++ simulator and save its answers.

The RTL tests compare the Verilog engine against these files, both the results and
the cycle counts. The simulator lives in a separate repository
(systolic-accel-sim), so the answers are committed here and CI does not need it.

    python scripts/make_golden.py --accelsim ../systolic-accel-sim/build/accelsim
"""

from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np

A_DRAM, W_DRAM, C_DRAM = 0x0, 0x10000, 0x20000

PROGRAM = """\
.equ SPM 0x80000000
load   dst=SPM src0={a:#x} rows={m} cols={k}
load   dst=SPM+0x1000 src0={w:#x} rows=8 cols=8
matmul dst=SPM+0x2000 src0=SPM src1=SPM+0x1000 m={m} k={k} n={n} type=i8
store  dst={c:#x} src0=SPM+0x2000 rows={m} cols={cbytes}
halt
"""

# (name, m, k, n, value style)
CASES = [
    ("tile_8x8x8", 8, 8, 8, "random"),
    ("one_row", 1, 8, 8, "random"),
    ("tall_64", 64, 8, 8, "random"),
    ("tall_256", 256, 8, 8, "random"),
    ("narrow_k3_n5", 16, 3, 5, "random"),
    ("k1_n1", 9, 1, 1, "random"),
    ("odd_m37_k7_n6", 37, 7, 6, "random"),
    ("all_min", 12, 8, 8, "min"),
    ("all_max", 12, 8, 8, "max"),
    ("min_times_max", 12, 8, 8, "minmax"),
    ("zeros", 10, 8, 8, "zeros"),
    ("sparse", 40, 8, 8, "sparse"),
]


def values(rng: np.random.Generator, shape, style: str, which: str) -> np.ndarray:
    if style == "random":
        return rng.integers(-128, 128, shape, dtype=np.int8)
    if style == "min":
        return np.full(shape, -128, np.int8)
    if style == "max":
        return np.full(shape, 127, np.int8)
    if style == "minmax":
        return np.full(shape, -128 if which == "a" else 127, np.int8)
    if style == "zeros":
        return np.zeros(shape, np.int8)
    if style == "sparse":
        x = rng.integers(-128, 128, shape, dtype=np.int8)
        x[rng.random(shape) < 0.8] = 0
        return x
    raise ValueError(style)


def run_case(accelsim: Path, name: str, m: int, k: int, n: int, style: str, seed: int) -> dict:
    rng = np.random.default_rng(seed)
    a = values(rng, (m, k), style, "a")
    # The whole 8x8 weight tile is filled, but only its k x n corner may be used:
    # the rest is noise that the hardware must ignore.
    w = rng.integers(-128, 128, (8, 8), dtype=np.int8)
    w[:k, :n] = values(rng, (k, n), style, "w")

    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        a.tofile(d / "a.bin")
        w.tofile(d / "w.bin")
        (d / "p.s").write_text(
            PROGRAM.format(a=A_DRAM, w=W_DRAM, c=C_DRAM, m=m, k=k, n=n, cbytes=4 * n)
        )
        subprocess.run(
            [
                str(accelsim), "run", str(d / "p.s"),
                "--init", f"{d / 'a.bin'}@{A_DRAM:#x}",
                "--init", f"{d / 'w.bin'}@{W_DRAM:#x}",
                "--dump", f"{C_DRAM:#x}:{m * n * 4}:{d / 'c.bin'}",
                "--stats-json", str(d / "s.json"),
            ],
            check=True,
            capture_output=True,
        )
        c = np.fromfile(d / "c.bin", dtype="<i4").reshape(m, n)
        stats = json.loads((d / "s.json").read_text())

    expect = a.astype(np.int64) @ w[:k, :n].astype(np.int64)
    if not np.array_equal(c, expect.astype(np.int32)):
        raise SystemExit(f"{name}: simulator disagrees with NumPy")

    return {
        "name": name,
        "m": m,
        "k": k,
        "n": n,
        "a": a.tolist(),
        "w": w.tolist(),
        "c": c.tolist(),
        "matrix_busy": stats["matrix_busy"],
        "matrix_weight_load": stats["matrix_weight_load"],
        "matrix_bank_stalls": stats["matrix_bank_stalls"],
        "pe_ops": stats["pe_ops"],
    }


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--accelsim", type=Path, required=True)
    p.add_argument("--out", type=Path,
                   default=Path(__file__).resolve().parent.parent / "tests/golden/matmul.json")
    args = p.parse_args()

    cases = [run_case(args.accelsim, *case, seed=i) for i, case in enumerate(CASES)]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({"source": "systolic-accel-sim accelsim", "cases": cases}))
    for c in cases:
        print(f"{c['name']:16} m={c['m']:3} k={c['k']} n={c['n']}  matrix_busy={c['matrix_busy']}"
              f"  (weight load {c['matrix_weight_load']}, bank stalls {c['matrix_bank_stalls']})")


if __name__ == "__main__":
    main()

"""Constrained-random test of the matmul engine with a scoreboard and coverage.

Each cycle the driver picks the engine's inputs, then the monitor samples its outputs,
the scoreboard checks them and the coverage collector records what happened.
Transactions vary shape, data and timing (stalls, back-to-back starts, idle gaps,
resets in the middle of a matmul). The test fails if any check fails or any coverage
bin is never hit; the report goes to out/coverage_matmul.txt.
"""

from __future__ import annotations

import os
import random
from dataclasses import dataclass, field
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

from coverage import Coverage
from models import DIM, matmul_busy_cycles, matmul_reference, pack, unpack

IN_W, ACC_W = 8, 32
MAX_M = 256
TRANSACTIONS = int(os.environ.get("TRANSACTIONS", "600"))
REPORT = Path(__file__).resolve().parents[1] / "out" / "coverage_matmul.txt"


# ---- stimulus ---------------------------------------------------------------

@dataclass
class Txn:
    m: int
    k: int
    n: int
    a: list
    w: list
    data: str
    stall_mode: str
    gap: int  # idle cycles before start (0 = back to back)
    reset_at: int | None  # busy cycle at which to pull reset, if any
    expect: list = field(default_factory=list)


def pick(rng, table):
    r, acc = rng.random(), 0.0
    for weight, value in table:
        acc += weight
        if r < acc:
            return value() if callable(value) else value
    return table[-1][1]() if callable(table[-1][1]) else table[-1][1]


def random_txn(rng: random.Random) -> Txn:
    m = pick(rng, [(0.08, 1), (0.25, lambda: rng.randint(2, 8)), (0.42, lambda: rng.randint(9, 64)),
                   (0.20, lambda: rng.randint(65, MAX_M - 1)), (0.05, MAX_M)])
    dim = [(0.2, 1), (0.5, lambda: rng.randint(2, DIM - 1)), (0.3, DIM)]
    k, n = pick(rng, dim), pick(rng, dim)
    if m == MAX_M and rng.random() < 0.5:
        k = n = DIM  # coverage closure: the largest matmul the engine accepts
    data = pick(rng, [(0.40, "random"), (0.1, "zeros"), (0.15, "extremes"),
                      (0.15, "sparse"), (0.1, "small"), (0.05, "max_product"),
                      (0.05, "min_product")])

    def value():
        if data == "random":
            return rng.randint(-128, 127)
        if data == "zeros":
            return 0
        if data == "extremes":
            return rng.choice([-128, 127])
        if data == "sparse":
            return 0 if rng.random() < 0.8 else rng.randint(-128, 127)
        if data == "small":
            return rng.randint(-3, 3)
        return -128  # max_product: -128 x -128; min_product: -128 x 127 (W set below)

    a = [[value() for _ in range(k)] for _ in range(m)]
    # Noise outside the k x n corner of the weight tile must be ignored.
    w = [[rng.randint(-128, 127) for _ in range(DIM)] for _ in range(DIM)]
    for i in range(k):
        for j in range(n):
            w[i][j] = 127 if data == "min_product" else value()
    stall_mode = pick(rng, [(0.4, "none"), (0.3, "light"), (0.2, "heavy"), (0.1, "bursts")])
    gap = pick(rng, [(0.5, 0), (0.5, lambda: rng.randint(1, 5))])
    reset_at = None
    if rng.random() < 0.06:
        reset_at = rng.randint(0, matmul_busy_cycles(m) - 1)
    return Txn(m, k, n, a, w, data, stall_mode, gap, reset_at,
               matmul_reference(a, w, k, n, ACC_W))


# ---- coverage plan ------------------------------------------------------------

def coverage_plan() -> Coverage:
    cov = Coverage("matmul_engine")
    for name, d in [("one_row", "m = 1"), ("short", "2 <= m <= 8"), ("medium", "9 <= m <= 64"),
                    ("long", "65 <= m <= 255"), ("max", "m = 256, the buffer size")]:
        cov.bin("shape_m", name, d)
    for g in ("shape_k", "shape_n"):
        for name, d in [("one", "1"), ("partial", "2..7"), ("full", "8")]:
            cov.bin(g, name, d)
    cov.bin("shape_cross", "full_tile_max_m", "m = 256, k = 8, n = 8")
    cov.bin("shape_cross", "k1_n8", "single input, full output width")
    cov.bin("shape_cross", "k8_n1", "full input, single output")
    for name, d in [("a_all_zero", "every A value is 0"),
                    ("w_all_zero", "the k x n weight corner is all 0"),
                    ("a_has_min", "A contains -128"), ("a_has_max", "A contains 127"),
                    ("w_has_min", "W contains -128"), ("w_has_max", "W contains 127"),
                    ("min_times_min", "a product of -128 x -128 (needs all 16 bits)"),
                    ("c_largest", "C = 8 x 16384, the largest possible dot product"),
                    ("c_most_negative", "C = 8 x -16256, the most negative dot product")]:
        cov.bin("data", name, d)
    for name, d in [("back_to_back", "start on the first cycle the engine is ready again"),
                    ("idle_gap", "idle cycles between matmuls"),
                    ("stall_in_load", "stall while loading weights"),
                    ("stall_in_stream", "stall while streaming"),
                    ("stall_first_stream_cycle", "stall on the first stream cycle"),
                    ("stall_last_stream_cycle", "stall on the cycle the last row leaves"),
                    ("stall_burst", "3 or more stall cycles in a row"),
                    ("stall_while_idle", "stall raised while idle (must be ignored)")]:
        cov.bin("timing", name, d)
    for name, d in [("reset_in_load", "reset while loading weights"),
                    ("reset_in_stream", "reset while streaming"),
                    ("reset_after_rows", "reset after some rows of C left"),
                    ("start_after_reset", "a matmul started right after a reset")]:
        cov.bin("reset", name, d)
    return cov


def sample_txn(cov: Coverage, t: Txn) -> None:
    m = t.m
    cov.hit("shape_m", "one_row" if m == 1 else "short" if m <= 8 else "medium" if m <= 64
            else "long" if m < MAX_M else "max")
    for g, v in (("shape_k", t.k), ("shape_n", t.n)):
        cov.hit(g, "one" if v == 1 else "full" if v == DIM else "partial")
    if m == MAX_M and t.k == DIM and t.n == DIM:
        cov.hit("shape_cross", "full_tile_max_m")
    if t.k == 1 and t.n == DIM:
        cov.hit("shape_cross", "k1_n8")
    if t.k == DIM and t.n == 1:
        cov.hit("shape_cross", "k8_n1")
    flat_a = [v for row in t.a for v in row]
    corner = [t.w[i][j] for i in range(t.k) for j in range(t.n)]
    if not any(flat_a):
        cov.hit("data", "a_all_zero")
    if not any(corner):
        cov.hit("data", "w_all_zero")
    for name, vals, v in (("a_has_min", flat_a, -128), ("a_has_max", flat_a, 127),
                          ("w_has_min", corner, -128), ("w_has_max", corner, 127)):
        if v in vals:
            cov.hit("data", name)
    if any(t.a[i][r] == -128 and t.w[r][c] == -128
           for i in range(m) for r in range(t.k) for c in range(t.n)):
        cov.hit("data", "min_times_min")
    flat_c = [v for row in t.expect for v in row]
    if DIM * 16384 in flat_c:
        cov.hit("data", "c_largest")
    if DIM * -16256 in flat_c:
        cov.hit("data", "c_most_negative")


# ---- scoreboard ---------------------------------------------------------------

class Scoreboard:
    def __init__(self, log):
        self.log = log
        self.errors: list[str] = []
        self.current: Txn | None = None
        self.rows: dict = {}
        self.busy = 0
        self.stalls = 0
        self.completed = 0
        self.aborted = 0

    def error(self, msg: str) -> None:
        if len(self.errors) < 20:
            self.log.error(msg)
        self.errors.append(msg)

    def start(self, t: Txn) -> None:
        if self.current is not None:
            self.error("start accepted while a matmul was in progress")
        self.current, self.rows, self.busy, self.stalls = t, {}, 0, 0

    def reset(self) -> None:
        if self.current is not None:
            self.aborted += 1
        self.current = None

    def cycle(self, busy: int, stall: int, c_valid: int, c_index: int, c_row: list, done: int,
              in_reset: bool) -> None:
        if in_reset:
            if c_valid or done:
                self.error(f"output during reset: c_valid={c_valid} done={done}")
            return
        t = self.current
        if t is None:
            if c_valid or done or busy:
                self.error(f"activity with no matmul: busy={busy} c_valid={c_valid} done={done}")
            return
        if busy:
            self.busy += 1
            self.stalls += stall
        if c_valid:
            if c_index in self.rows:
                self.error(f"row {c_index} written twice")
            elif c_index >= t.m:
                self.error(f"row index {c_index} past m={t.m}")
            elif c_row[:t.n] != t.expect[c_index] or any(c_row[t.n:]):
                self.error(f"m={t.m} k={t.k} n={t.n} row {c_index}: got {c_row} "
                           f"want {t.expect[c_index]}")
            self.rows[c_index] = True
        if done:
            if len(self.rows) != t.m:
                self.error(f"done after {len(self.rows)} of {t.m} rows")
            want = matmul_busy_cycles(t.m, self.stalls)
            if self.busy != want:
                self.error(f"m={t.m}: busy {self.busy} cycles, want {want}")
            self.completed += 1
            self.current = None


# ---- the test -----------------------------------------------------------------

@cocotb.test()
async def constrained_random(dut):
    rng = random.Random(cocotb.RANDOM_SEED)
    cov = coverage_plan()
    sb = Scoreboard(dut._log)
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

    prev_stall = 0
    stall_run = 0
    just_reset = False
    after_done = False  # the engine finished a matmul on the previous cycle

    async def clock(**inputs):
        """Drive inputs for one cycle, then monitor, check and cover it."""
        nonlocal prev_stall, stall_run
        for k_, v in inputs.items():
            getattr(dut, k_).value = v
        await ReadOnly()
        out = dict(
            ready=int(dut.ready.value), busy=int(dut.busy.value), done=int(dut.done.value),
            c_valid=int(dut.c_valid.value),
            c_index=int(dut.c_index.value) if dut.c_valid.value else 0,
            c_row=unpack(int(dut.c_row.value), DIM, ACC_W),
        )
        in_reset = not int(dut.rst_n.value)
        stall = int(dut.stall.value)
        sb.cycle(out["busy"], stall, out["c_valid"], out["c_index"], out["c_row"], out["done"],
                 in_reset)
        stall_run = stall_run + 1 if stall and out["busy"] else 0
        if stall_run >= 3:
            cov.hit("timing", "stall_burst")
        if stall and out["ready"]:
            cov.hit("timing", "stall_while_idle")
        await FallingEdge(dut.clk)
        for k_ in inputs:
            if k_ in ("a_we", "w_we", "start"):
                getattr(dut, k_).value = 0
        return out

    abuf = [[0] * DIM for _ in range(MAX_M)]  # what the A buffer holds
    wbuf = [[0] * DIM for _ in range(DIM)]
    a_rows_written = 0

    for _ in range(TRANSACTIONS):
        back_to_back = after_done and rng.random() < 0.4
        if back_to_back:
            # Run again on what the buffers already hold: no writes, so the start
            # lands on the first cycle the engine is ready.
            t = random_txn(rng)
            t.m = rng.randint(1, a_rows_written)
            t.a = [abuf[i][:t.k] for i in range(t.m)]
            t.w = [row[:] for row in wbuf]
            t.data, t.gap = "reused", 0
            if t.reset_at is not None:
                t.reset_at = rng.randint(0, matmul_busy_cycles(t.m) - 1)
            t.expect = matmul_reference(t.a, t.w, t.k, t.n, ACC_W)
        else:
            t = random_txn(rng)
            # Fill the buffers while idle.
            for i in range(max(t.m, DIM)):
                inputs = {}
                if i < t.m:
                    abuf[i] = t.a[i] + [0] * (DIM - t.k)
                    inputs.update(a_we=1, a_waddr=i, a_wdata=pack(abuf[i], IN_W))
                if i < DIM:
                    wbuf[i] = t.w[i][:]
                    inputs.update(w_we=1, w_waddr=i, w_wdata=pack(t.w[i], IN_W))
                inputs["stall"] = int(rng.random() < 0.02)
                await clock(**inputs)
                dut.stall.value = 0
            a_rows_written = max(a_rows_written, t.m)
            for _ in range(t.gap):
                await clock(stall=int(rng.random() < 0.05))
            dut.stall.value = 0
        sample_txn(cov, t)

        out = await clock(start=1, m=t.m, k=t.k, n=t.n)
        assert out["ready"], "engine not ready at start"
        sb.start(t)
        cov.hit("timing", "back_to_back" if back_to_back else "idle_gap")
        if just_reset:
            cov.hit("reset", "start_after_reset")
        just_reset = False
        after_done = False

        # Run it.
        busy_seen = 0  # busy cycles so far, including stalls
        active = 0  # busy cycles that were not stalled
        burst = 0
        while True:
            if t.stall_mode == "none":
                stall = 0
            elif t.stall_mode == "light":
                stall = int(rng.random() < 0.1)
            elif t.stall_mode == "heavy":
                stall = int(rng.random() < 0.5)
            else:
                if burst == 0 and rng.random() < 0.08:
                    burst = rng.randint(3, 6)
                stall = int(burst > 0)
                burst = max(0, burst - 1)
            reset = t.reset_at is not None and busy_seen == t.reset_at
            phase = "load" if active < DIM else "stream"
            if reset:
                cov.hit("reset", "reset_in_load" if phase == "load" else "reset_in_stream")
                if sb.rows:
                    cov.hit("reset", "reset_after_rows")
                dut.rst_n.value = 0
                dut.stall.value = stall
                await ReadOnly()
                sb.cycle(int(dut.busy.value), stall, int(dut.c_valid.value), 0, [],
                         int(dut.done.value), True)
                sb.reset()
                await FallingEdge(dut.clk)
                for _ in range(rng.randint(0, 2)):
                    await clock(stall=int(rng.random() < 0.3))
                dut.rst_n.value = 1
                dut.stall.value = 0
                just_reset = True
                after_done = False
                break
            out = await clock(stall=stall)
            if out["busy"]:
                if stall:
                    cov.hit("timing", "stall_in_load" if phase == "load" else "stall_in_stream")
                    if phase == "stream" and active == DIM:
                        cov.hit("timing", "stall_first_stream_cycle")
                    if phase == "stream" and active == matmul_busy_cycles(t.m) - 1:
                        cov.hit("timing", "stall_last_stream_cycle")
                busy_seen += 1
                active += 0 if stall else 1
            if out["done"]:
                after_done = True
                break
            assert busy_seen < 10 * matmul_busy_cycles(t.m) + 100, "engine hung"
        dut.stall.value = 0

    REPORT.parent.mkdir(exist_ok=True)
    report = cov.report()
    summary = (f"\n{sb.completed} matmuls checked, {sb.aborted} cut short by reset, "
               f"{len(sb.errors)} scoreboard errors\n")
    REPORT.write_text(report + summary)
    dut._log.info("\n%s%s", report, summary)
    assert not sb.errors, f"{len(sb.errors)} scoreboard errors, first: {sb.errors[0]}"
    assert not cov.missed(), f"coverage holes: {cov.missed()}"

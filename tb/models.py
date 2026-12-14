"""Python reference models for the RTL."""

from __future__ import annotations


def wrap(value: int, bits: int) -> int:
    """Two's-complement wraparound to `bits` bits."""
    value &= (1 << bits) - 1
    return value - (1 << bits) if value >> (bits - 1) else value


class MacModel:
    """Cycle model of rtl/mac.sv: call step() once per rising clock edge."""

    def __init__(self, in_w: int = 8, acc_w: int = 32):
        self.in_w, self.acc_w = in_w, acc_w
        self.reset()

    def reset(self):
        self.weight = 0
        self.a_out = 0
        self.psum_out = 0

    def step(self, rst_n: int, en: int, w_load: int, w_in: int, a_in: int, psum_in: int):
        if not rst_n:
            self.reset()
            return
        product = a_in * self.weight  # uses the weight from before this edge
        if w_load:
            self.weight = w_in
        if en:
            self.a_out = a_in
            self.psum_out = wrap(psum_in + product, self.acc_w)


DIM = 8
WEIGHT_LOAD_CYCLES = DIM
FILL_DRAIN_CYCLES = 2 * DIM - 1


def matmul_busy_cycles(m: int, stalls: int = 0) -> int:
    """Matrix-unit time for one matmul, same formula as the C++ simulator."""
    return WEIGHT_LOAD_CYCLES + m + FILL_DRAIN_CYCLES + stalls


def matmul_reference(a, w, k: int, n: int, acc_w: int = 32):
    """C = A x W[:k, :n] with acc_w-bit wraparound, as lists of ints."""
    return [
        [wrap(sum(row[i] * w[i][j] for i in range(k)), acc_w) for j in range(n)]
        for row in a
    ]


def pack(values, width: int) -> int:
    """Pack signed ints into one vector, element 0 in the low bits."""
    out = 0
    for i, v in enumerate(values):
        out |= (v & ((1 << width) - 1)) << (i * width)
    return out


def unpack(vector: int, count: int, width: int):
    return [wrap(vector >> (i * width), width) for i in range(count)]

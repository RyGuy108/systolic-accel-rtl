"""MAC cell against the Python model: directed corners, then 10,000 random cycles."""

from __future__ import annotations

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge

from models import MacModel

INT8 = (-128, 127)
INT32 = (-(2**31), 2**31 - 1)


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    for name in ("en", "w_load", "w_in", "a_in", "psum_in"):
        getattr(dut, name).value = 0
    dut.rst_n.value = 0
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    return MacModel()


async def cycle(dut, model, **inputs):
    """Drive inputs at the falling edge, clock once, then compare outputs."""
    for name, value in inputs.items():
        getattr(dut, name).value = value
    await RisingEdge(dut.clk)
    model.step(**{k: inputs[k] for k in ("rst_n", "en", "w_load", "w_in", "a_in", "psum_in")})
    await ReadOnly()
    got = (dut.a_out.value.signed_integer, dut.psum_out.value.signed_integer)
    want = (model.a_out, model.psum_out)
    assert got == want, f"inputs {inputs}: got a_out, psum_out = {got}, want {want}"
    await FallingEdge(dut.clk)


def inputs(rst_n=1, en=1, w_load=0, w_in=0, a_in=0, psum_in=0):
    return dict(rst_n=rst_n, en=en, w_load=w_load, w_in=w_in, a_in=a_in, psum_in=psum_in)


@cocotb.test()
async def corners(dut):
    model = await setup(dut)
    # -128 * -128 is the one product that needs all 16 bits.
    await cycle(dut, model, **inputs(w_load=1, w_in=-128))
    await cycle(dut, model, **inputs(a_in=-128))
    assert model.psum_out == 16384
    # Wraps past the top and the bottom of int32.
    await cycle(dut, model, **inputs(a_in=-128, psum_in=INT32[1]))
    assert model.psum_out == INT32[0] + 16383
    await cycle(dut, model, **inputs(w_load=1, w_in=127))
    await cycle(dut, model, **inputs(a_in=-128, psum_in=INT32[0]))
    assert model.psum_out == INT32[1] - 16255
    # en low holds the outputs; the weight still loads.
    await cycle(dut, model, **inputs(en=0, w_load=1, w_in=3, a_in=5, psum_in=7))
    await cycle(dut, model, **inputs(a_in=2, psum_in=1))
    assert model.psum_out == 7
    # Reset clears everything, including the stored weight.
    await cycle(dut, model, **inputs(rst_n=0, a_in=9, psum_in=9))
    await cycle(dut, model, **inputs(a_in=9, psum_in=9))
    assert model.psum_out == 9


def pick(rng: random.Random, low: int, high: int) -> int:
    """Mostly uniform, often an edge value, so overflow and zeros come up a lot."""
    roll = rng.random()
    if roll < 0.15:
        return rng.choice((low, high, 0, -1, 1))
    if roll < 0.25:
        return rng.choice((low + rng.randrange(256), high - rng.randrange(256)))
    return rng.randint(low, high)


@cocotb.test()
async def random_10000(dut):
    model = await setup(dut)
    rng = random.Random(cocotb.RANDOM_SEED)
    wraps = 0
    for _ in range(10_000):
        stimulus = inputs(
            rst_n=0 if rng.random() < 0.005 else 1,
            en=0 if rng.random() < 0.1 else 1,
            w_load=1 if rng.random() < 0.2 else 0,
            w_in=pick(rng, *INT8), a_in=pick(rng, *INT8), psum_in=pick(rng, *INT32))
        raw = stimulus["psum_in"] + stimulus["a_in"] * model.weight
        wraps += stimulus["rst_n"] and stimulus["en"] and not INT32[0] <= raw <= INT32[1]
        await cycle(dut, model, **stimulus)
    dut._log.info("10,000 random cycles matched the model, %d of them wrapped", wraps)
    assert wraps > 100, "random stimulus should overflow the accumulator often"

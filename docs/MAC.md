# Phase 1: the MAC cell

`rtl/mac.sv` is one processing element (PE) of the 8x8 weight-stationary array. It holds
one int8 weight, multiplies the int8 activation passing through by it, adds the partial
sum from the PE above, and registers two outputs: the activation (to the right) and the
new partial sum (down). `en = 0` freezes both registers, which is how the whole array
stalls on a scratchpad bank conflict.

## Test

`tb/test_mac.py` runs the RTL in Verilator under cocotb and checks every cycle against
`MacModel` in `tb/models.py`:

- directed corners: -128 x -128 (the one product that needs all 16 bits), wraparound
  at the top and bottom of int32, holding with `en = 0`, reset clearing the weight;
- 10,000 random cycles, biased toward edge values (-128, 127, 0, values near the int32
  limits), with random resets, stalls and weight loads. The test requires more than 100
  of those cycles to overflow the accumulator, so wraparound is really exercised.

To check that the test can fail, I broke one bit of the product in the RTL and reran it:
it failed on the first cycle that bit mattered.

## Blocking vs non-blocking assignments

`=` (blocking) updates a variable immediately, so later statements in the same block see
the new value. `<=` (non-blocking) schedules the update for the end of the time step, so
every statement in the block, and every other block triggered by the same clock edge,
sees the old value.

The rule I follow: `=` inside `always_comb`, `<=` inside `always_ff`. The datapath
(`product`, `sum`) is combinational and written with `=` because each line depends on the
one before. The registers (`weight`, `a_out`, `psum_out`) use `<=`. That matters in the
array: PE (r, c) reads `a_out` of PE (r, c-1) at the same clock edge that PE (r, c-1)
updates it. With `<=` every PE sees its neighbour's value from before the edge, which is
what real flip-flops do, so data moves exactly one PE per cycle. With `=` the result would
depend on the order the simulator happens to evaluate the blocks, and an activation could
race through several PEs in one cycle.

## Accumulator sizing

- An int8 x int8 product needs 16 bits: the range is -16,256 (127 x -128) to 16,384
  (-128 x -128). That last value does not fit in int16's 15 magnitude bits plus sign,
  which is why the product is computed at `2 * IN_W` signed and the corner test checks it.
- A column adds 8 products, so one 8x8 tile needs `16 + log2(8) = 19` bits.
- The accumulator is 32 bits anyway, for two reasons. The C++ simulator accumulates
  across K tiles (`acc` mode) and int16 runs as four int8 passes shifted into place, so
  the RTL must produce the same int32 result. And at 32 bits a full-scale int8 dot
  product can be about 2^31 / 2^14 = 131,000 terms long before it can overflow.
- When it does overflow it wraps, two's complement, exactly like the simulator's `int32`
  adder. Saturating would be a different answer from the model, so the test checks the
  wrap.

# Phase 5: synthesis and timing

Run with `scripts/synth.sh` (Yosys 0.33 + nextpnr-ice40 from Ubuntu 24.04). The engine has
hundreds of wide ports, more than any package has pins, so place-and-route uses a pin
wrapper (`syn/synth_top.sv`, `syn/synth_mac.sv`) that shifts inputs in one bit at a time
and folds every output bit into one registered pin. No logic is removed, so the timing
paths inside the engine are the real ones.

## Results

| Run | Part | Logic cells | BRAM | DSP | Fmax |
| --- | --- | --- | --- | --- | --- |
| One MAC, LUT multiplier | iCE40 HX8K | 438 | 0 | 0 | 77.5 MHz |
| One MAC, DSP multiplier | iCE40 UP5K | 113 | 0 | 1 | 95.5 MHz |
| 4x4 engine, LUT multipliers, first version | iCE40 HX8K | 5,159 (67%) | 2 | 0 | 70.0 MHz |
| 4x4 engine, LUT multipliers, after the fix below | iCE40 HX8K | 5,190 (67%) | 2 | 0 | 74.2 MHz |
| 8x8 engine, LUT multipliers | resources only | 20,384 LUT4 | 8 | 0 | does not fit |
| 8x8 engine, DSP multipliers | resources only | 399 LUT4 | 8 | 64 | does not fit |
| 8x8 engine, Xilinx 7-series | resources only | 616 LUTs, 1,837 FFs | 1 RAMB36 | 64 DSP48E1 | fits an XC7A35T; no open place-and-route |

The full 8x8 array fits no iCE40 part: with LUT multipliers it needs about 2.7x the
7,680 cells of the largest one, and with DSP multipliers it needs 64 MAC blocks where the
UP5K has 8. Yosys's Xilinx flow maps it to 64 DSP48E1 blocks, which fits the smallest common
Artix-7 (XC7A35T, 90 DSP48s), but there is no open place-and-route for 7-series here, so
there is no Fmax for it.
The 4x4 engine is the same RTL with `DIM=4`.

The A buffer (rows of activations) now maps to block RAM. That needed a synchronous read:
the engine reads row `step+1` one cycle ahead, so the data is in the RAM's output register
when the array needs it.

## What limits the clock speed

The clock period has to cover the slowest register-to-register path. Two things showed up.

**First version (70.0 MHz).** The slowest path started in the control logic: the `step`
counter, through the `step < m` compare (a carry chain), through the mux that zeroes
rows past the end of the matrix, into row 0's multipliers and then the 32-bit adder. The
control decision sat in series with the math.

**Fix.** The "is this row valid" bit and the k mask are now registered one cycle early,
next to the buffer read. Row 0's multipliers start from registers, the same as every other
PE. All tests still pass with the same cycle counts.

**After the fix (74.2 MHz, +6%).** The slowest path is inside a PE: a neighbour's `a_out`
register, the 8x8 LUT multiplier, and the 32-bit accumulator adder into `psum_out`. About
6.5 ns of the 13.5 ns is logic and the rest is routing between cells, which is typical on
FPGAs. A single MAC alone runs at 77.5 MHz, so the engine is now close to its PE's limit.

**Ways to go faster**, cheapest first:
- Use the DSP blocks: the multiply-add then runs in hard logic (95.5 MHz for one MAC
  here, and hundreds of MHz on bigger FPGAs).
- Register the product inside the PE (one more pipeline stage). The array gets one cycle
  more latency but each stage holds half the logic.
- Shorter accumulator: 19 bits is enough for an 8-deep int8 dot product; 32 bits is kept
  so tiles can be accumulated, as in the simulator.
- Floorplanning keeps neighbouring PEs physically close, which cuts the routing part.

## Not done here

Vendor tools (Vivado, Quartus) were not available, so there is no Artix-7 timing number.

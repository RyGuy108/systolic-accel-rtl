# Phase 2: the 8x8 array and its control

- `rtl/systolic_array.sv`: 8x8 grid of `mac` cells. Row r holds row r of the weight tile
  (input index k = r), column c holds output column c. Activations move right, partial
  sums move down, and the bottom of column c carries finished dot products.
- `rtl/matmul_engine.sv`: one `matmul` instruction. A and W buffers with write ports,
  the control FSM, the input skew registers, the output de-skew registers and protocol
  assertions.

## Control FSM

| State | Cycles | What happens |
| --- | --- | --- |
| IDLE | until `start` | `ready = 1`; latches m, k, n |
| LOAD | 8 | one weight row per cycle into the array (rows past k and columns past n load 0) |
| STREAM | m + 15 | row t of A enters at step t; row i of C leaves at step i + 15 |
| DONE | 1 | `done` pulses, back to IDLE |

`stall` freezes LOAD and STREAM for a cycle, the way a bank conflict freezes the array in
the simulator. Busy time is `8 + m + 15 + stalls`, the same formula as the C++ model
(`docs/TIMING.md` in systolic-accel-sim).

## Input skew

PE (r, c) needs `A[i][r]` at the same cycle the partial sum for row i arrives from above.
The partial sum for row i reaches row r of the array r cycles after it starts at row 0,
and the activation reaches column c after c cycles. So row r of the array must receive
`A[i][r]` r cycles later than row 0 does: at stream step t, array row r gets
`A[t - r][r]`. The engine keeps a short shift register per row (row 1 delays 1 cycle,
row 7 delays 7) and feeds zeros once A runs out, so the inputs enter as a diagonal
wavefront.

The same skew appears on the way out: column c finishes row i at step `i + 8 + c`, so
column 0 is 7 cycles ahead of column 7. A de-skew register holds column c for `7 - c`
cycles so a whole row of C leaves together at step `i + 15`. Those 7 cycles of input skew
and 7 of column fall-through, plus one, are the 15 fill and drain cycles in every matmul.

## Compared with the C++ simulator

`scripts/make_golden.py` runs 12 matmuls through `accelsim` (from systolic-accel-sim) and
saves A, W, C and the simulator's cycle statistics in `tests/golden/matmul.json`. CI uses
that file, so it does not need the simulator. The weight tile is filled with noise outside
its k x n corner, which both models must ignore.

| Case | m x k x n | RTL busy cycles | Simulator `matrix_busy` |
| --- | --- | --- | --- |
| tile_8x8x8 | 8 x 8 x 8 | 31 | 31 |
| one_row | 1 x 8 x 8 | 24 | 24 |
| tall_64 | 64 x 8 x 8 | 87 | 87 |
| tall_256 | 256 x 8 x 8 | 279 | 279 |
| narrow_k3_n5 | 16 x 3 x 5 | 39 | 39 |
| k1_n1 | 9 x 1 x 1 | 32 | 32 |
| odd_m37_k7_n6 | 37 x 7 x 6 | 60 | 60 |
| all_min | 12 x 8 x 8 | 35 | 35 |
| all_max | 12 x 8 x 8 | 35 | 35 |
| min_times_max | 12 x 8 x 8 | 35 | 35 |
| zeros | 10 x 8 x 8 | 33 | 33 |
| sparse | 40 x 8 x 8 | 63 | 63 |

Every C matches bit for bit. `tb/test_matmul.py` also replays all 12 cases with random
stalls (results unchanged, busy cycles = simulator cycles + stalls) and runs 200 random
shapes against the Python reference.

To regenerate the file after changing the simulator:

```
python scripts/make_golden.py --accelsim ../systolic-accel-sim/build/accelsim
```

# Phase 3: constrained-random verification

`tb/test_random.py` runs 600 random matmuls through the engine. Each cycle a driver sets
the inputs, a monitor samples the outputs, a scoreboard checks them against the Python
reference model, and a coverage collector (`tb/coverage.py`) records what was exercised.
The SVA checker `rtl/matmul_engine_sva.sv` is bound to the engine and watches every
cycle at the same time. The test fails on any scoreboard error, any assertion, or any
coverage bin left at zero, and it writes the report to `out/coverage_matmul.txt` (CI
keeps it as an artifact).

## Constraints

| Knob | Distribution |
| --- | --- |
| m | 1 (8%), 2..8 (25%), 9..64 (42%), 65..255 (20%), 256 (5%) |
| k, n | 1 (20%), 2..7 (50%), 8 (30%); at m = 256 half the runs force k = n = 8 |
| data | random, all zeros, only -128/127, 80% zeros, small (-3..3), all products -128 x -128, all products -128 x 127 |
| weights outside k x n | always random noise, which must be ignored |
| stalls | none, 10%, 50%, or bursts of 3 to 6 cycles; occasional stalls while idle |
| spacing | 40% of starts land on the first cycle the engine is ready again (back to back), the rest after buffer writes and up to 5 idle cycles |
| reset | 6% of matmuls get reset at a random cycle of the load or stream, for 1 to 3 cycles |

## Scoreboard

On an accepted start the scoreboard computes the expected C. While the engine runs it
checks every row of C as it leaves (value, index, no row twice, no row past m, zeros past
n), counts busy and stall cycles, and at `done` checks that all m rows came out and that
busy time is `8 + m + 15 + stalls`. A reset drops the matmul in flight; while reset is
held, any `c_valid` or `done` is an error, and so is any output with no matmul running.

## Coverage plan

The bins say what I need to have seen before I trust the engine, grouped by what could go
wrong:

- **Shape** (m, k, n and a few crosses): the edges of every counter and mask. m = 1 and
  m = 256 are the ends of the row counter and the buffer; k = 1 and n = 1 test the masks
  that zero unused weight rows and output columns; m = 256 with k = n = 8 is the largest
  matmul.
- **Data**: all zeros (nothing hides behind a zero result), -128 and 127 on both sides,
  a -128 x -128 product (the one product that needs all 16 bits), and the largest and most
  negative possible dot products (the accumulator's real range).
- **Timing**: back-to-back starts, idle gaps, stalls during load, during stream, on the
  first stream cycle and on the cycle the last row leaves, bursts of stalls, and stall
  raised while idle (must be ignored). These are the places a counter or the skew
  registers could slip by a cycle.
- **Reset**: during load, during stream, after some rows already left, and a start right
  after reset. Reset mid-run is where state that is not reset (the buffers) meets state
  that is.

Every bin is hit on every seed I tried (1 to 6). `full_tile_max_m` was missed on seed 4
at first (0.45% of runs), so I biased m = 256 toward k = n = 8; that is the usual way to
close a coverage hole: change the constraints, not the bins.

## Assertions (SVA)

| Property | Checks |
| --- | --- |
| `a_start_only_when_ready` | the host never starts a busy engine |
| `a_start_then_busy` | an accepted start makes the engine busy next cycle |
| `a_ready_xor_busy` | ready and busy are never both high |
| `a_valid_needs_busy` | a row leaves only while busy and not stalled |
| `a_rows_in_order` | rows leave as 0, 1, 2, ... |
| `a_row_below_m` | no row index past m |
| `a_done_after_all_rows` | done only after all m rows |
| `a_done_one_cycle_then_ready` | done is a one-cycle pulse, then the engine is ready |
| `a_stall_keeps_busy` | a stalled engine cannot finish on that cycle |
| `a_quiet_in_reset` | while reset is held, ready, busy, done and c_valid are low |

`tests/test_rtl.py::test_assertions_fire` holds `start` high while the engine is busy and
checks that `a_start_only_when_ready` stops the simulation, so a checker that silently
stopped running would be noticed.

## The bug it found

The first run failed with 17 scoreboard errors, all `output during reset: c_valid=1`.
Reset is synchronous, so in the cycle where `rst_n` is low the state register still holds
the interrupted matmul, and `c_valid` (decoded from that state) could still be high. A
store unit listening to `c_valid` would have written a row of a cancelled matmul into the
scratchpad. The directed tests never reset in the middle of a run, so only the random
reset bins reached it.

The fix gates `ready`, `busy`, `done` and `c_valid` with `rst_n` (commit "Gate engine
outputs with reset"). `a_quiet_in_reset` now guards it: putting the old `c_valid` back
makes that assertion fire at the first mid-run reset, and the scoreboard flags it too.

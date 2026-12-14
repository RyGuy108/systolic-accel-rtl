# Phase 4: async FIFO between the DMA engine and the array

`rtl/async_fifo.sv` carries 64-bit words from the DMA clock domain to the array clock
domain. It is the classic Gray-pointer FIFO: binary pointers for addressing, Gray copies
that cross between domains through two-flop synchronizers, and full and empty flags each
computed in their own domain.

## Why Gray code pointers

A pointer has to cross from one clock domain to the other, and the receiving flip-flops
sample it at a moment unrelated to when it changes. If several bits change at once (a
binary count going from 0111 to 1000 changes all four), each bit can be caught before or
after its change, and the receiver can see any mix: 0000, 1111, 0101... a value that was
never the pointer. Full and empty computed from that value can be wrong, so the writer
overwrites unread data or the reader reads garbage.

A Gray code changes exactly one bit per increment. When the synchronizer samples it
mid-change, that one bit settles to 0 or 1, and either way the result is the old pointer
or the new one, both values the pointer really had. (Metastability on that bit is what
the second flop is for: it gives it a full cycle to resolve.)

The pointers are one bit wider than the address. The extra bit counts laps, so equal
pointers mean empty and pointers one lap apart mean full. In Gray code "one lap apart"
is: top two bits inverted, the rest equal.

Because the synchronized pointer is always a few cycles old, the flags are conservative:
the writer may see "full" a little after space has freed up, and the reader may see
"empty" a little after data has arrived. That costs throughput, never correctness. The
proof below checks exactly this.

## Formal proof

`scripts/prove_fifo.sh` runs Yosys and `yosys-smtbmc` (the engine SymbiYosys uses) with
`clk2fflogic`, which turns both clocks into ordinary inputs that the solver may toggle in
any order, so every interleaving of the two clocks' edges is covered.
`formal/async_fifo.sby` is the same setup for SymbiYosys. SymbiYosys itself is not
installed here (only Ubuntu's yosys and the yices solver from PyPI), so the script calls
the engine directly.

Properties (the `ifdef FORMAL` block at the end of `rtl/async_fifo.sv`):

- the Gray pointers match the binary ones, and each one changes at most one bit per step;
- occupancy never exceeds the depth (no overflow, no underflow);
- each synchronized pointer is an older value of the one it follows
  (`rq2 <= rq1 <= rbin <= wq2 <= wq1 <= wbin`);
- not-full means there is really room, and not-empty means there is really data;
- data integrity: for an arbitrary pointer value, the word written there stays in memory
  while it is live and is what the read side sees when it gets there;
- covers: the FIFO fills, a tracked word is read, and it drains after a full lap.

Results, for depth 4 and depth 8 (4-bit data):

| Check | Depth 4 | Depth 8 |
| --- | --- | --- |
| BMC from reset | 34 steps, pass | 58 steps, pass |
| k-induction (holds for all time) | pass | pass |
| Covers reached | 3 of 3 | 3 of 3 |

To make sure the proof is not passing by accident I broke the design four ways, and each
one fails: full detected with only the top bit inverted (the classic Gray-code mistake),
empty computed from the current instead of the next pointer, writes that ignore full,
and binary pointers crossing instead of Gray ones. Reading from the wrong address fails
the data-integrity property.

Assumptions: both domains start in reset and then stay out of it. Resetting one side
alone while the other keeps running is not covered; the engine resets both together.

## Two-clock simulation

`tb/test_async_fifo.py` pushes 3,000 random 64-bit words through with unrelated clocks:
write 4 ns / read 10.3 ns, write 9.7 ns / read 3.1 ns, 5 ns / 5.006 ns (edges slowly
sliding past each other) and 6.1 ns / 6.7 ns, with random valid patterns and pauses on
the read side. Every word arrives once, in order, the FIFO both fills and drains in every
case, and Verilator lint with `-Wall` is clean. The same "only top bit inverted" bug
makes this test fail on the first word.

Simulation cannot show metastability (Verilator flops never go metastable); that is what
the Gray code and the synchronizers are for, and what the formal step-by-step property
checks.

#!/usr/bin/env bash
# Formal proof of rtl/async_fifo.sv with Yosys and yosys-smtbmc.
#
# This runs the same steps as formal/async_fifo.sby (SymbiYosys, multiclock on) without
# needing sby installed: clk2fflogic turns both clocks into ordinary inputs sampled by
# the solver's global clock, so the proof covers every interleaving of their edges.
# For each FIFO size it runs a bounded check from reset (bmc) and then k-induction
# (prove), which holds for all time, not just the first DEPTH steps.
#
#   scripts/prove_fifo.sh            # depth 4 and depth 8
#   SOLVER=bitwuzla scripts/prove_fifo.sh  # another SMT solver
set -euo pipefail
cd "$(dirname "$0")/.."
SOLVER=${SOLVER:-yices}
OUT=out/formal
mkdir -p "$OUT"

for addr_w in 2 3; do
  name="fifo_depth$((1 << addr_w))"
  yosys -q -l "$OUT/$name.yosys.log" -p "
    read_verilog -formal -sv rtl/async_fifo.sv
    chparam -set DATA_W 4 -set ADDR_W $addr_w async_fifo
    prep -top async_fifo
    memory_map
    opt -fast
    clk2fflogic
    opt_clean
    write_smt2 -wires $OUT/$name.smt2
  "
  steps=$((6 * (1 << addr_w) + 10))
  echo "== $name: bmc, $steps steps from reset"
  yosys-smtbmc -s "$SOLVER" -t "$steps" --dump-vcd "$OUT/$name.bmc.vcd" "$OUT/$name.smt2" \
    > "$OUT/$name.bmc.log" || { tail -20 "$OUT/$name.bmc.log"; exit 1; }
  tail -1 "$OUT/$name.bmc.log"
  echo "== $name: k-induction"
  yosys-smtbmc -s "$SOLVER" -i -t 12 --dump-vcd "$OUT/$name.induction.vcd" "$OUT/$name.smt2" \
    > "$OUT/$name.induction.log" || { tail -20 "$OUT/$name.induction.log"; exit 1; }
  tail -1 "$OUT/$name.induction.log"
  echo "== $name: cover (full, a tracked read, drained after a lap)"
  yosys-smtbmc -s "$SOLVER" -c -t "$steps" --dump-vcd "$OUT/$name.cover.vcd" "$OUT/$name.smt2" \
    > "$OUT/$name.cover.log" || { tail -20 "$OUT/$name.cover.log"; exit 1; }
  tail -1 "$OUT/$name.cover.log"
done
echo "PASS: async_fifo proved for depth 4 and 8"

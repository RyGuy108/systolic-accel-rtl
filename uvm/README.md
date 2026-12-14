# UVM test for the MAC cell

`mac_uvm_tb.sv` is a standard UVM 1.2 testbench for `rtl/mac.sv`: sequence item with
corner-biased constraints, reset and random sequences (10,000 cycles), driver, monitor,
scoreboard with a reference model of the cell, and a covergroup (signed extremes, weight
loads, stalls, resets, accumulator overflow). It checks the same things as
`tb/test_mac.py`, written the way verification teams write it.

Verilator and Icarus can't run UVM, so it runs on EDA Playground (free, needs an account):

1. Open edaplayground.com and sign in.
2. Left pane, Testbench + Design: Language "SystemVerilog/Verilog", UVM/OVM "UVM 1.2",
   Tools & Simulators "Synopsys VCS" (Cadence Xcelium or Aldec Riviera-PRO also work).
3. Paste `uvm/mac_uvm_tb.sv` into `testbench.sv` and `rtl/mac.sv` into `design.sv`.
4. Run options: `+UVM_TESTNAME=mac_random_test` (optional; the test is the default).
5. Press Run. The log ends with a line like
   `[SCORE] 10001 cycles checked, 0 errors, ... overflows, coverage ...%` and
   `UVM_ERROR : 0`.

It has not been run under a real UVM library yet (none is available in this repo's CI).
It does elaborate cleanly in the slang compiler against a small stand-in for `uvm_pkg`,
so syntax, types and the covergroup are checked.

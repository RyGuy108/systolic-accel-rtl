# systolic-accel-rtl

The 8x8 int8 weight-stationary systolic array from
[systolic-accel-sim](https://github.com/RyGuy108/systolic-accel-sim), in
SystemVerilog, verified with Verilator and cocotb against Python models and against the
C++ simulator's results and cycle counts.

| Part | File | Notes |
| --- | --- | --- |
| MAC cell | `rtl/mac.sv` | [docs/MAC.md](docs/MAC.md) |
| 8x8 array | `rtl/systolic_array.sv` | [docs/ARRAY.md](docs/ARRAY.md) |
| Matmul engine and FSM | `rtl/matmul_engine.sv` | [docs/ARRAY.md](docs/ARRAY.md) |
| Protocol assertions | `rtl/matmul_engine_sva.sv` | [docs/VERIFICATION.md](docs/VERIFICATION.md) |
| Random test, scoreboard, coverage | `tb/test_random.py` | [docs/VERIFICATION.md](docs/VERIFICATION.md) |
| Async FIFO (DMA to array) | `rtl/async_fifo.sv` | [docs/FIFO.md](docs/FIFO.md) |
| FPGA synthesis and timing | `scripts/synth.sh` | [docs/SYNTHESIS.md](docs/SYNTHESIS.md) |
| UVM test of the MAC cell | `uvm/mac_uvm_tb.sv` | [uvm/README.md](uvm/README.md) |

## Run the tests

Needs Verilator 5 and Python 3.10+ (CI uses Ubuntu 24.04's Verilator 5.020).

```
pip install -r requirements.txt
python -m pytest -v tests
```

`SEED=123 python -m pytest tests` changes the random seed. Builds go to `sim_build/`; the
functional coverage report goes to `out/coverage_matmul.txt`.

## Formal proof of the FIFO

Needs Yosys with `yosys-smtbmc` (Ubuntu's `yosys` package) and the yices solver
(`pip install yices-solver`):

```
scripts/prove_fifo.sh
```

With SymbiYosys installed, `sby -f formal/async_fifo.sby` runs the same checks.

## Synthesis

Needs Yosys and nextpnr-ice40 (Ubuntu packages `yosys nextpnr-ice40 fpga-icestorm`):

```
scripts/synth.sh
```

Reports go to `out/synth/`. Results and what limits the clock are in
[docs/SYNTHESIS.md](docs/SYNTHESIS.md).

## Layout

```
rtl/        SystemVerilog
tb/         cocotb testbenches and Python reference models
tests/      pytest entry points and golden data from the C++ simulator
scripts/    make_golden.py (runs accelsim to refresh tests/golden), prove_fifo.sh, synth.sh
formal/     SymbiYosys file for the FIFO proof
syn/        pin wrappers for place-and-route
uvm/        UVM testbench for EDA Playground
docs/       design notes per phase
```

#!/usr/bin/env bash
# Synthesis and place-and-route on Lattice iCE40 parts with the open tools
# (yosys + nextpnr-ice40, Ubuntu packages). Writes reports to out/synth/.
#
#   scripts/synth.sh          all runs (a few minutes)
#   scripts/synth.sh quick    MAC runs only
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=out/synth
mkdir -p "$OUT"
RTL="rtl/mac.sv rtl/systolic_array.sv rtl/matmul_engine.sv"

# name, top, yosys extra (chparam / -dsp), nextpnr device flags
run() {
  local name=$1 top=$2 chp=$3 dsp=$4 dev=$5
  echo "== $name"
  yosys -q -l "$OUT/$name.ylog" -p "read_verilog -sv $RTL syn/synth_mac.sv syn/synth_top.sv; \
    $chp synth_ice40 $dsp -top $top -json $OUT/$name.json; tee -q -o $OUT/$name.stat stat"
  nextpnr-ice40 $dev --json "$OUT/$name.json" --freq 12 --seed 1 \
    --log "$OUT/$name.pnr.log" -q >/dev/null 2>&1 || true
  grep -E "Max frequency" "$OUT/$name.pnr.log" | tail -1 || echo "   (did not place)"
  grep -E "ICESTORM_LC:|ICESTORM_RAM:|ICESTORM_DSP:" "$OUT/$name.pnr.log" | head -3 || true
}

run mac_lut synth_mac "" "" "--hx8k --package ct256"
run mac_dsp synth_mac "" "-dsp" "--up5k --package sg48"
[ "${1:-}" = quick ] && exit 0
run eng4_lut synth_top "chparam -set DIM 4 synth_top;" "" "--hx8k --package ct256"

# Full 8x8 size: resource counts only (it does not fit any iCE40 part).
for v in lut dsp; do
  d=""; [ $v = dsp ] && d="-dsp"
  echo "== eng8_$v (resources only)"
  yosys -q -p "read_verilog -sv $RTL syn/synth_top.sv; synth_ice40 $d -top synth_top; \
    tee -q -o $OUT/eng8_$v.stat stat"
  grep -E "SB_LUT4|SB_MAC16|SB_RAM40_4K|SB_DFF" "$OUT/eng8_$v.stat" | awk '{s[$1]+=$2} END {for (k in s) print "   " k, s[k]}'
done

echo "== eng8_xc7 (resources only)"
yosys -q -p "read_verilog -sv $RTL syn/synth_top.sv; synth_xilinx -family xc7 -top synth_top; \
  tee -q -o $OUT/eng8_xc7.stat stat"
grep -A30 "design hierarchy" "$OUT/eng8_xc7.stat" | grep -E "LUT|DSP48E1|RAMB|FDRE" || true

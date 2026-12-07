#!/bin/sh
set -eu

root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
output_dir=${1:-"$root/build/estimates"}
mkdir -p "$output_dir"
output_dir=$(CDPATH='' cd "$output_dir" && pwd)
cd "$root"

sv2v --top=mlkem_bd rtl/pkg/kyber_pkg.sv rtl/arith/*.sv rtl/poly/*.sv \
    rtl/hash/*.sv rtl/sample/*.sv rtl/codec/*.sv rtl/kem/*.sv rtl/io/*.sv \
    fpga/mlkem_bd.v > "$output_dir/mlkem.v"

cd "$output_dir"
for lanes in 0 4; do
    printf 'Estimating Series-7 resources for NTT_LANES=%s\n' "$lanes"
    yosys -Q -T -p "read_verilog mlkem.v; chparam -set NTT_LANES $lanes mlkem_bd; synth_xilinx -family xc7 -top mlkem_bd; stat -tech xilinx" \
        > "xc7-$lanes.log"
done
printf 'Synthesis logs are in %s\n' "$output_dir"

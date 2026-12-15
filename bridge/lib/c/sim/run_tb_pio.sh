#!/bin/sh
# Run tb_pio.v. Usage: sh run_tb_pio.sh [rtl|net]
#   rtl (default): the committed Verilog
#   net: bridge_loopback/ffpga/build/post_synth_results.v (needs a build);
#        CELLS_SIM=<path to yosys xilinx/cells_sim.v>
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
bridge=$dir/../../..
kind=${1:-rtl}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

gp6=${GP6:-"/Applications/Go Configure Software Hub.app/Contents/MacOS"}
cells=${CELLS_SIM:-"$gp6/external/yosys/v37/share/xilinx/cells_sim.v"}

# result <iverilog parameter options> -> number of mismatches
result() {
    if [ "$kind" = net ]; then
        iverilog -g2012 -s tb_pio "$@" -o "$work/sim.vvp" "$dir/tb_pio.v" \
            "$bridge/bridge_loopback/ffpga/build/post_synth_results.v" "$cells"
    else
        iverilog -g2012 -s tb_pio "$@" -o "$work/sim.vvp" "$dir/tb_pio.v" \
            "$bridge/bridge_loopback/ffpga/src/top.v" \
            "$bridge/lib/fpga/bridge_core.v" "$bridge/lib/fpga/bridge_core_std.v" \
            "$bridge/lib/fpga/bridge_core_sck.v" "$bridge/lib/fpga/spi_front_sck.v" \
            "$bridge/lib/fpga/spi_target.v"
    fi
    vvp -n "$work/sim.vvp" | sed -n 's/^RESULT errors=//p'
}

# run <label> <phases> <parameter options>
run() {
    label=$1 phases=$2
    shift 2
    failed=0 total=0
    for p in $phases; do
        e=$(result -Ptb_pio.PHASE="$p" "$@")
        total=$((total + 1))
        [ "$e" = 0 ] || failed=$((failed + 1))
    done
    echo "$kind $label: failing phases $failed/$total"
}

all="0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19"
some="0 3 6 9 12 15 18"

# divider x256: 8 MHz, 7.8125 MHz, 6 MHz (rounded up), 4 MHz
for div in 1000 1024 1334 2000; do
    run "late sampling, div256=$div" "$all" -Ptb_pio.DIV256="$div"
done
for skew in 16 32 40; do
    run "late sampling, 8 MHz, MISO +${skew}ns" "$some" \
        -Ptb_pio.DIV256=1000 -Ptb_pio.SKEW="$skew"
done
run "rising-edge sampling, 8 MHz (expected to fail)" "$some" \
    -Ptb_pio.DIV256=1000 -Ptb_pio.EARLY=1

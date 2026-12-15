#!/bin/sh
# Build one variant of the integrated top.
# Usage: build.sh <name> <ENABLE_STREAM> <ENABLE_MBOX> <ENABLE_REG> <SCK_SYNC> [SCK period ns, default 40] [REG_AW, default 5] [REG_DW, default 8]
# -> variants/<name>/ (.ffpga, ffpga/, export/FPGA_bitstream_MCU.bin, build.log)
set -eu
cd "$(dirname "$0")"
N="$1"; ES="$2"; EM="$3"; ER="$4"; SS="$5"; P="${6:-40}"; AW="${7:-5}"; DW="${8:-8}"
D="variants/$N"
rm -rf "$D"
mkdir -p "$D/ffpga/src" "$D/ffpga/timing-constraints"
sed -e "s/parameter ENABLE_STREAM = 1/parameter ENABLE_STREAM = $ES/" \
    -e "s/parameter ENABLE_MBOX   = 1/parameter ENABLE_MBOX   = $EM/" \
    -e "s/parameter ENABLE_REG    = 1/parameter ENABLE_REG    = $ER/" \
    -e "s/parameter SCK_SYNC      = 1/parameter SCK_SYNC      = $SS/" \
    -e "s/parameter REG_AW        = 5/parameter REG_AW        = $AW/" \
    -e "s/parameter REG_DW        = 8/parameter REG_DW        = $DW/" \
    ffpga/src/top.v > "$D/ffpga/src/top.v"
HALF=$(awk "BEGIN{print $P/2}")
sed -e "s/-name lac0_clk {lac0_clk} -period [0-9.]* -waveform {0 [0-9.]*}/-name lac0_clk {lac0_clk} -period $P.000 -waveform {0 $HALF}/" \
    ffpga/timing-constraints/top.sdc > "$D/ffpga/timing-constraints/top.sdc"
python3 gen.py "$D/$N.ffpga"
sh ../../tools/build_bitstream.sh "$D/$N.ffpga" "$D/export" > "$D/build.log" 2>&1 \
  && echo "build OK $N" || { echo "build FAIL $N"; tail -8 "$D/build.log"; }

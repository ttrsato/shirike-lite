#!/bin/sh
# Build every comparison variant (about 1 minute each). REG_AW=5, REG_DW=6.
# name         S M R SCK_SYNC
cd "$(dirname "$0")"
for v in "sck_all 1 1 1 1" "sck_stream 1 0 0 1" "sck_reg 0 0 1 1" "sck_mbox 0 1 0 1" \
         "std_all 1 1 1 0" "std_stream 1 0 0 0" "std_reg 0 0 1 0" "std_mbox 0 1 0 0"; do
  set -- $v
  ./build.sh "$1" "$2" "$3" "$4" "$5" 40 5 6 2>&1 | head -1
  grep -h "CLBs:\|CLB FFs:\|CLB LUT5s:" "variants/$1/ffpga/build/resource-utilization-report.log" 2>/dev/null | tr -s ' ' | tr '\n' ' '; echo
done

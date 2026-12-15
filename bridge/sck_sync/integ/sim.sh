#!/bin/sh
# Simulation sweep. Usage:
#   sim.sh rtl <SCK_SYNC 0|1> [EN_S EN_M EN_R]        RTL of lib/fpga + ffpga/src/top.v
#   sim.sh net <variant dir> <SCK_SYNC 0|1> [EN_S EN_M EN_R]   post-synthesis netlist
# One PASS/FAIL line per condition (SCK half period x clock tree delay x phase to
# the 50MHz clock), then a summary. VCD is never written.
set -u
cd "$(dirname "$0")"
MODE="$1"; shift
if [ "$MODE" = net ]; then V="$1"; shift; fi
SS="$1"; ES="${2:-1}"; EM="${3:-1}"; ER="${4:-1}"
CELLS="/Applications/Go Configure Software Hub.app/Contents/MacOS/external/yosys/v37/share/xilinx/cells_sim.v"
LIB=../../lib/fpga
OUT="${TMPDIR:-/tmp}/sck_integ_$MODE.$$.vvp"
if [ "$MODE" = rtl ]; then
  EXTRA=""
  SRC="ffpga/src/top.v $LIB/bridge_core.v $LIB/bridge_core_std.v $LIB/bridge_core_sck.v $LIB/spi_front_sck.v $LIB/spi_target.v"; DEF=""
else
  SRC="$V/ffpga/build/post_synth_results.v"; DEF="-DNETLIST"; EXTRA="$CELLS"
fi
if [ "$SS" = 1 ]; then HALVES="${HALVES:-62.5 32 20}"; GAP_=${GAP:-200}; else HALVES="${HALVES:-125 62.5}"; GAP_=${GAP:-300}; fi
LACS="${LACS:-3 8}"; PHASES="${PHASES:-0 3 7 11 13 17}"
[ "$SS" = 1 ] || LACS=3
fail=0; n=0
for half in $HALVES; do for lac in $LACS; do for phase in $PHASES; do
  n=$((n+1))
  iverilog -g2012 $DEF -s tb_top -Ptb_top.SCK_SYNC=$SS -Ptb_top.EN_S=$ES -Ptb_top.EN_M=$EM -Ptb_top.EN_R=$ER -Ptb_top.REG_DW=${RDW:-8} \
    -Ptb_top.HALF=$half -Ptb_top.LAC_DLY=$lac -Ptb_top.PHASE=$phase -Ptb_top.GAP=$GAP_ -Ptb_top.GUARD=${GUARD:-100} \
    -o "$OUT" ffpga/sim/tb_top.v $SRC ${EXTRA:+"$EXTRA"} 2>&1 | grep -v "timescale\|cells_sim" | head -3
  r=$(vvp "$OUT" | grep -E "^PASS|^FAIL|  FAIL" | head -4 | tr '\n' ' ')
  echo "$MODE SCK_SYNC=$SS S/M/R=$ES$EM$ER HALF=$half LAC=$lac PHASE=$phase GAP=$GAP_ : $r"
  case "$r" in PASS*) ;; *) fail=$((fail+1));; esac
done; done; done
rm -f "$OUT"
echo "$MODE SCK_SYNC=$SS S/M/R=$ES$EM$ER summary: $n conditions, $fail failed"

#!/usr/bin/env python3
"""統合版 (SCK_SYNC=1) の .ffpga を生成する。使い方: gen.py <output.ffpga>

bridge/tools/gen_ffpga.py を読み込み、ピン割り当てに LaC 3 本 (
実機確認した record) を足す。ライブラリは bridge/lib/fpga (既定) をそのまま使う。
<output> の隣に ffpga/src/top.v と ffpga/timing-constraints/top.sdc が必要。
"""
import pathlib
import sys

sys.dont_write_bytecode = True
here = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent.parent / "tools"))
import gen_ffpga  # noqa: E402

gen_ffpga.RECORDS = list(gen_ffpga.RECORDS) + [
    ("CLK_t[0:0]_E_in0", "lac0_clk"),               # LOGIC_AS_CLK0
    ("IOB_t[0:0]_xy[31:11]_out0", "ref_lac0_clk"),  # REF_LOGIC_AS_CLK0
    ("IOB_t[0:0]_xy[31:12]_out0", "lac0_en"),       # LOGIC_AS_CLK0_EN
]

if __name__ == "__main__":
    gen_ffpga.main()

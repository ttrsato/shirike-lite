#!/usr/bin/env python3
"""GP6 で空プロジェクトを作り、XML を編集して bridge_loopback.ffpga を作る。

使い方: gen_ffpga.py [--compiler-version 23|22] <output.ffpga>

GP6 --tcl の create_project で一時フォルダに SLG47910V-bb の空プロジェクトを
作り、その .ffpga だけを編集して <output> に書く（雛形の .ffpga は不要）。
編集するのは、ソース・ライブラリ・SDC の登録、ピン割り当て (records)、
openedTabs、合成とビルドの設定、動作条件 (電圧・温度)、nvmData で、
ほかは生成されたまま残す。
nvmData (OSC/PLL/GPIO/BRAM の設定) は固定値に置き換える（NVM_DATA を参照）。
<output> の隣の ffpga/src/top.v が必要。
ライブラリは bridge/lib/fpga/ から <output> の ffpga/lib/ へ毎回コピーする
(コピー側は編集しない)。LIB_FILES に無い ffpga/lib/*.v は削除する。
<output> の隣に ffpga/timing-constraints/top.sdc があれば登録する。
GP6 の場所は環境変数 GP6 で変えられる（既定は macOS のインストール先）。
"""
import argparse
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile

GP6 = os.environ.get(
    "GP6", "/Applications/Go Configure Software Hub.app/Contents/MacOS/GP6")
PART = "SLG47910V-bb"
GP6_TIMEOUT = 120
# 新規プロジェクトの既定は 59。実機で確認したビルドは Yosys 0.37 なので固定する。
YOSYS_VERSION = "37"
# OSC/PLL/GPIO/BRAM の設定。実機確認した bridge_loopback の値と crc32 の組を
# そのまま入れる。値を変えるときは crc32 も計算し直すこと (ffpga_checksum.py)。
# (新規プロジェクトの既定値のままだとビットストリームが 2 バイト変わる)
NVM_DATA = (
    "0 0 0 28 0 0 0 0 A5 A5 A5 A5 0 0 0 0 0 0 0 0 "
    "5A 5A 5A 5A 2 0 0 0 22 22 22 22 22 22 22 22 22 22 0 0 "
    "2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0"
)
NVM_CRC32 = "0x1BDEACD8"

# 動作条件。新規プロジェクトでは空で、GUI で開くとエラーになる。
SPECS = [
    ("vddSpecs", 'vddMin="1.05" vddTyp="1.1" vddMax="1.15"'),          # VDDC
    ("vdd2Specs", 'vdd2Min="1.71" vdd2Typ="2.5" vdd2Max="3.465"'),     # VDDIO
    ("tempSpecs", 'tempMin="-40" tempTyp="25" tempMax="85"'),
]

LIB_SRC = pathlib.Path(__file__).resolve().parent.parent / "lib" / "fpga"
LIB_FILES = ["bridge_core.v", "bridge_core_std.v", "bridge_core_sck.v",
             "spi_front_sck.v", "spi_target.v"]

# (record id, port-name)
RECORDS = [
    # CLK_t[0:0]_N_out0/1 は BRAM の読み/書きクロック出力なので付けない
    ("CLK_t[0:0]_W_in0", "clk"),
    ("IOB_t[0:0]_xy[0:10]_in0", "spi_ss_n"),        # GPIO4
    ("IOB_t[0:0]_xy[0:22]_in0", "spi_mosi"),        # GPIO5
    ("IOB_t[0:0]_xy[0:23]_out0", "spi_miso"),       # GPIO6
    ("IOB_t[0:0]_xy[0:23]_out1", "spi_miso_en"),
    ("IOB_t[0:0]_xy[0:25]_out0", "clk_en"),         # OSC_EN
    ("IOB_t[0:0]_xy[0:9]_in0", "spi_sck"),          # GPIO3
    ("IOB_t[0:0]_xy[31:10]_in0", "rst_n"),          # 7seg と同じ割り当て
    ("IOB_t[0:0]_xy[31:4]_out0", "irq_fast_n"),     # GPIO18 -> RP2040 GP14
    ("IOB_t[0:0]_xy[31:4]_out1", "irq_fast_n_oe"),
    ("IOB_t[0:0]_xy[31:5]_out0", "irq_n"),          # GPIO17 -> RP2040 GP15
    ("IOB_t[0:0]_xy[31:5]_out1", "irq_n_oe"),
]


def sub_once(text, pattern, repl, what):
    """pattern をちょうど 1 箇所だけ repl に置き換える。"""
    text, n = re.subn(pattern, lambda m: repl, text, flags=re.S)
    if n != 1:
        sys.exit("error: %s が %d 箇所" % (what, n))
    return text


def set_element(text, parent, tag, value):
    """<parent> の中の <tag> の値を value にする。同名の要素が別の親にもある。"""
    blocks = list(re.finditer(r"<%s>.*?</%s>" % (parent, parent), text, re.S))
    if len(blocks) != 1:
        sys.exit("error: <%s> が %d 箇所" % (parent, len(blocks)))
    block = sub_once(blocks[0].group(0),
                     r"<%s\s*/>|<%s>[^<]*</%s>" % (tag, tag, tag),
                     "<%s>%s</%s>" % (tag, value, tag),
                     "<%s> 内の <%s>" % (parent, tag))
    return text[:blocks[0].start()] + block + text[blocks[0].end():]


def create_empty_project(work_dir, name):
    """GP6 --tcl で空プロジェクトを作り、.ffpga のパスを返す。"""
    tcl = work_dir / "create.tcl"
    tcl.write_text(
        "create_project %s --dir {%s} --name {%s}\n"
        "save_project\n"
        "close_project\n" % (PART, work_dir, name), encoding="utf-8")
    proc = subprocess.Popen([GP6, "--tcl", str(tcl)], start_new_session=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        log = proc.communicate(timeout=GP6_TIMEOUT)[0]
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)  # 子プロセスごと止める
        proc.communicate()
        sys.exit("error: GP6 が %d 秒で終わらない" % GP6_TIMEOUT)
    ffpga = work_dir / name / (name + ".ffpga")
    if proc.returncode != 0 or not ffpga.exists():
        sys.stderr.write(log.decode("utf-8", "replace"))
        sys.exit("error: create_project に失敗 (終了コード %d)" % proc.returncode)
    return ffpga


def edit_project(text, sdc, compiler_version):
    """空プロジェクトの XML にソース、ピン、設定を書き込む。"""
    lib = "".join('                <module filename="%s"/>\n' % n for n in LIB_FILES)
    text = sub_once(text, r"<scr>.*?</scr>|<scr/>",
                    '<scr>\n                <module filename="top.v"/>\n'
                    "            </scr>", "<scr>")
    text = sub_once(text, r"<lib/>", "<lib>\n%s            </lib>" % lib, "<lib/>")
    if sdc:
        text = sub_once(text, r"<timing-constraints/>",
                        "<timing-constraints>\n"
                        '                <module filename="top.sdc"/>\n'
                        "            </timing-constraints>", "<timing-constraints/>")
    records = "".join(
        '                <record id="%s">\n'
        "                    <port-name>%s</port-name>\n"
        "                </record>\n" % r for r in RECORDS)
    text = sub_once(text, r'<records filter="16"/>',
                    '<records filter="16">\n%s            </records>' % records,
                    "<records/>")
    text = sub_once(text, r"<openedTabs>.*?</openedTabs>",
                    "<openedTabs>\n            <openedTab>top.v</openedTab>\n"
                    "        </openedTabs>", "<openedTabs>")
    text = sub_once(text, r"(?<=<nvmData registerLenght=\"480\">)[^<]*(?=</nvmData>)",
                    NVM_DATA, "<nvmData>")
    text = sub_once(text, r'(?<=</nvmData>)\s*<checksum crc32="0x[0-9A-F]+" version="2"/>',
                    '\n        <checksum crc32="%s" version="2"/>' % NVM_CRC32,
                    "<nvmData> の checksum")
    for tag, attrs in SPECS:
        text = sub_once(text, r"<%s/>" % tag, "<%s %s/>" % (tag, attrs),
                        "<%s/>" % tag)
    # widemux (true) と LUTRAM は合成後ネットリストが壊れた実績がある
    text = set_element(text, "synthesize", "enableHardMultiplexerResources", "false")
    text = set_element(text, "synthesize", "additionalArguments", "-nolutram")
    text = set_element(text, "synthesize", "yosysVersion", YOSYS_VERSION)
    text = set_element(text, "generateBitstream", "compilerVersion", compiler_version)
    # VCD は既定で出さない
    text = set_element(text, "simulation", "wavedumpOutputFormat", "0")
    return text


def top_ports(top_v):
    src = re.sub(r"//[^\n]*", "", top_v.read_text(encoding="utf-8"))
    return set(re.findall(
        r"\(\*\s*iopad_external_pin[^*]*\*\)\s*(?:input|output)\s*(?:\[[^\]]*\])?\s*(\w+)", src))


def main():
    parser = argparse.ArgumentParser(description="bridge_loopback.ffpga を生成する")
    parser.add_argument("--compiler-version", choices=["23", "22"], default="23",
                        help="配置配線ツールの版（Ubuntu ビルドは 22 も可）")
    parser.add_argument("output", type=pathlib.Path)
    args = parser.parse_args()
    output = args.output.resolve()
    fpga_dir = output.parent / "ffpga"

    ports = top_ports(fpga_dir / "src" / "top.v")
    mapped = {name for _, name in RECORDS}
    if ports != mapped:
        sys.exit("error: top.v と RECORDS の不一致: top のみ=%s, records のみ=%s"
                 % (sorted(ports - mapped), sorted(mapped - ports)))

    with tempfile.TemporaryDirectory(prefix="gen_ffpga.") as tmp:
        empty = create_empty_project(pathlib.Path(tmp).resolve(), output.stem)
        text = empty.read_bytes().decode("utf-8")

    crlf = "\r\n" in text
    text = text.replace("\r\n", "\n")
    sdc = (fpga_dir / "timing-constraints" / "top.sdc").exists()
    text = edit_project(text, sdc, args.compiler_version)
    if crlf:
        text = text.replace("\n", "\r\n")

    (fpga_dir / "lib").mkdir(exist_ok=True)
    for old in (fpga_dir / "lib").glob("*.v"):
        if old.name not in LIB_FILES:
            old.unlink()
            print("removed", old)
    for name in LIB_FILES:
        shutil.copyfile(LIB_SRC / name, fpga_dir / "lib" / name)
    output.write_bytes(text.encode("utf-8"))
    print("wrote", output)


if __name__ == "__main__":
    main()

#!/bin/sh
# Go Configure (GP6) --tcl で GUI なしにビットストリームを生成する。
# 検証: 2026-12-12、雛形の 7seg プロジェクトで GUI 生成とバイト一致・再現性あり
#
# 使い方: build_bitstream.sh <project.ffpga> <export_dir>
#   export_dir には FPGA_bitstream_MCU.bin だけを残す。
#   OTP / FLASH_MEM 用は書き出されても削除する（使わない）。
#
# 注意:
# - --tcl は experimental。Go Configure の更新で API が変わりうる。
# - 打ち切り時は子プロセス (eda-placer) ごと止める。
# - puts は使えない (stdout チャネルなし)。成否は終了コードで見る。
set -eu

GP6="${GP6:-/Applications/Go Configure Software Hub.app/Contents/MacOS/GP6}"
TIMEOUT="${BUILD_TIMEOUT:-300}"

if [ $# -ne 2 ]; then
  echo "usage: $0 <project.ffpga> <export_dir>" >&2
  exit 2
fi
PROJECT="$1"
EXPORT_DIR="$2"
mkdir -p "$EXPORT_DIR"
# GP6 は相対パスをプロジェクトの build/ 基準で解決するので、絶対パスにする。
# （相対パスのままだと export 先がずれ、OTP / FLASH_MEM 用の削除も届かない）
PROJECT="$(cd "$(dirname "$PROJECT")" && pwd)/$(basename "$PROJECT")"
EXPORT_DIR="$(cd "$EXPORT_DIR" && pwd)"

TCL_FILE="$(mktemp /tmp/build_bitstream.XXXXXX.tcl)"
trap 'rm -f "$TCL_FILE"' EXIT
cat > "$TCL_FILE" <<EOF
open_project $PROJECT
synthesize
generate_bitstream
export_bitstream --dir $EXPORT_DIR
close_project
EOF

# timeout(1) が無い macOS 向け。プロセスグループごと止める。
perl -e '
  my ($timeout, @cmd) = @ARGV;
  my $pid = fork();
  if ($pid == 0) { setpgrp(0, 0); exec @cmd; exit 127; }
  $SIG{ALRM} = sub { kill "TERM", -$pid; sleep 2; kill "KILL", -$pid; exit 142; };
  alarm $timeout;
  waitpid($pid, 0);
  my $st = $?;
  exit(128 + ($st & 127)) if ($st & 127);
  exit($st >> 8);
' "$TIMEOUT" "$GP6" --tcl "$TCL_FILE"

# MCU 用以外は捨てる（export 先とプロジェクトの build/bitstream/ 両方）
PROJECT_DIR="$(dirname "$PROJECT")"
for d in "$EXPORT_DIR" "$PROJECT_DIR/ffpga/build/bitstream"; do
  rm -f "$d"/FPGA_bitstream_OTP.bin \
        "$d"/FPGA_bitstream_OTP.txt \
        "$d"/FPGA_bitstream_FLASH_MEM.bin \
        "$d"/FPGA_bitstream_FLASH_MEM.txt
done

ls -l "$EXPORT_DIR"

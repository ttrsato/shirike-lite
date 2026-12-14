#!/bin/sh
# 実機テスト実行スクリプト
# 使い方: sh tools/run_hw_test.sh [テスト.py]
#   既定はデバイス上の test_longrun_single.py を実行。
#   引数にローカル .py を渡すと mpremote run で送って実行。
# 結果は bridge/hw_test_result.txt に保存され、画面にも出る。
# mpremote の場所は環境変数 MPREMOTE で変更できる。
set -u
cd "$(dirname "$0")/.." || exit 1
MP="${MPREMOTE:-$(command -v mpremote || echo "$HOME/.venvs/mpremote/bin/mpremote")}"
OUT="hw_test_result.txt"
if [ ! -x "$MP" ]; then
  echo "mpremote が見つかりません: $MP" | tee "$OUT"
  exit 1
fi
{
  echo "=== hw test $(date '+%Y-%m-%d %H:%M:%S') ==="
  if [ $# -ge 1 ]; then
    echo "--- mpremote run $1 ---"
    "$MP" run "$1"
  else
    echo "--- mpremote exec test_longrun_single ---"
    "$MP" exec "import test_longrun_single"
  fi
  echo "=== exit: $? ==="
} 2>&1 | tee "$OUT"

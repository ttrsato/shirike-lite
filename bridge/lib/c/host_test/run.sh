#!/bin/sh
# Build and run the host test. Usage: run.sh [library dir (default: ..)] [extra cc flags]
# Output goes to stdout; the pioasm header is generated from src/bridge_spi.pio.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
lib=$(cd "${1:-$here/..}" && pwd); shift || true
work=${TMPDIR:-/tmp}/bridge_host_test.$$
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"
PICO_SDK_PATH=${PICO_SDK_PATH:-$HOME/pico-sdk}
PIOASM=${PIOASM:-$(command -v pioasm || true)}
if [ -z "$PIOASM" ]; then
  cmake -S "$PICO_SDK_PATH/tools/pioasm" -B "$work/pioasm" -DPIOASM_VERSION_STRING=host >/dev/null && cmake --build "$work/pioasm" >/dev/null
  PIOASM=$work/pioasm/pioasm
fi
"$PIOASM" -o c-sdk "$lib/src/bridge_spi.pio" "$work/bridge_spi.pio.h" >/dev/null
cc -std=c11 -Wall -Wextra -Werror -I"$here/stub" -I"$lib/include" -I"$lib/src" -I"$work" "$@" \
  -o "$work/t" "$here/test.c" "$here/stub.c" "$lib"/src/bridge.c "$lib"/src/bridge_frame.c \
  "$lib"/src/bridge_pio.c "$lib"/src/bridge_irq.c "$lib"/src/bridge_load.c
"$work/t"

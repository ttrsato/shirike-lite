# Turn a bitstream .bin into a C header.
# Usage: cmake -DIN=<bin> -DOUT=<header> -P gen_bitstream.cmake
file(SHA1 "${IN}" sha1)
file(READ "${IN}" hex HEX)
string(REGEX REPLACE "([0-9a-f][0-9a-f])" "0x\\1," bytes "${hex}")
file(WRITE "${OUT}"
    "// Generated from FPGA_bitstream_MCU.bin; do not edit.\n"
    "#define BITSTREAM_SHA1 \"${sha1}\"\n"
    "static const uint8_t bitstream[] = {${bytes}};\n")

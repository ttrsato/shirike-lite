# Measurement of the integrated SCK-synchronous bridge FPGA (sck_sync_int.bin).
# Needs PICO_SDK_PATH. The UF2 is sck_sync_int_test.uf2; it is NOT the
# bridge_hwtest of ../../bridge_loopback/c (that one tests the original FPGA).
cmake_minimum_required(VERSION 3.13)
include($ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake)
project(sck_sync_int_test C CXX ASM)
set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
pico_sdk_init()

add_subdirectory(${CMAKE_CURRENT_LIST_DIR}/../../../lib/c bridge)

set(BITSTREAM_BIN ${CMAKE_CURRENT_LIST_DIR}/../bin/sck_sync_int.bin)
set(GEN_BITSTREAM ${CMAKE_CURRENT_LIST_DIR}/../../../bridge_loopback/c/gen_bitstream.cmake)
add_custom_command(
    OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/bitstream.h
    COMMAND ${CMAKE_COMMAND} -DIN=${BITSTREAM_BIN}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bitstream.h
            -P ${GEN_BITSTREAM}
    DEPENDS ${BITSTREAM_BIN} ${GEN_BITSTREAM}
    VERBATIM
)

add_executable(sck_sync_int_test main.c ${CMAKE_CURRENT_BINARY_DIR}/bitstream.h)
target_include_directories(sck_sync_int_test PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
target_compile_options(sck_sync_int_test PRIVATE -Wall -Wextra)
target_link_libraries(sck_sync_int_test bridge)

# UART0 would use GP0/GP1, which are the bridge's MISO and CS.
pico_enable_stdio_uart(sck_sync_int_test 0)
pico_enable_stdio_usb(sck_sync_int_test 1)
pico_add_extra_outputs(sck_sync_int_test)

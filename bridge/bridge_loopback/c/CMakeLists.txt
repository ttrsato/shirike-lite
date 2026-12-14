# Hardware test of the bridge C library with the loopback bitstream.
# Needs PICO_SDK_PATH and ../export/FPGA_bitstream_MCU.bin.
cmake_minimum_required(VERSION 3.13)
include($ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake)
project(bridge_hwtest C CXX ASM)
set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
pico_sdk_init()

add_subdirectory(${CMAKE_CURRENT_LIST_DIR}/../../lib/c bridge)

set(BITSTREAM_BIN ${CMAKE_CURRENT_LIST_DIR}/../export/FPGA_bitstream_MCU.bin)
add_custom_command(
    OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/bitstream.h
    COMMAND ${CMAKE_COMMAND} -DIN=${BITSTREAM_BIN}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bitstream.h
            -P ${CMAKE_CURRENT_LIST_DIR}/gen_bitstream.cmake
    DEPENDS ${BITSTREAM_BIN} ${CMAKE_CURRENT_LIST_DIR}/gen_bitstream.cmake
    VERBATIM
)

add_executable(bridge_hwtest main.c ${CMAKE_CURRENT_BINARY_DIR}/bitstream.h)
target_include_directories(bridge_hwtest PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
target_compile_options(bridge_hwtest PRIVATE -Wall -Wextra)
target_link_libraries(bridge_hwtest bridge)

# UART0 would use GP0/GP1, which are the bridge's MISO and CS.
pico_enable_stdio_uart(bridge_hwtest 0)
pico_enable_stdio_usb(bridge_hwtest 1)
pico_add_extra_outputs(bridge_hwtest)

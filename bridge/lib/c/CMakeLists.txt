# Shrike-lite bridge library (Pico SDK).
# Use from a project, after pico_sdk_init():
#   add_subdirectory(<path>/bridge/lib/c bridge)
#   target_link_libraries(<app> bridge)

add_library(bridge INTERFACE)

target_sources(bridge INTERFACE
    ${CMAKE_CURRENT_LIST_DIR}/src/bridge.c
    ${CMAKE_CURRENT_LIST_DIR}/src/bridge_frame.c
    ${CMAKE_CURRENT_LIST_DIR}/src/bridge_irq.c
    ${CMAKE_CURRENT_LIST_DIR}/src/bridge_load.c
    ${CMAKE_CURRENT_LIST_DIR}/src/bridge_pio.c
)

target_include_directories(bridge INTERFACE
    ${CMAKE_CURRENT_LIST_DIR}/include
)

target_link_libraries(bridge INTERFACE
    pico_stdlib
    hardware_spi
    hardware_dma
    hardware_gpio
    hardware_irq
    hardware_pio
    hardware_clocks
)

# Assembled at build time into the build directory.
pico_generate_pio_header(bridge ${CMAKE_CURRENT_LIST_DIR}/src/bridge_spi.pio)

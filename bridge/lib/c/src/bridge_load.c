// bridge_load.c -- load a bitstream into the FPGA.
//
// The sequence mirrors flash() of the "shrike" module in the board's
// MicroPython firmware, recorded by running it against fake pin, SPI and
// sleep objects. This is the only code that drives PWR and EN.

#include "bridge_internal.h"

#include "hardware/gpio.h"
#include "pico/stdlib.h"

// Fixed wiring between the RP2040 and the FPGA's configuration port.
#define LOAD_SPI spi0
#define LOAD_BAUDRATE 1600000u
#define LOAD_PIN_MISO 0u
#define LOAD_PIN_SS 1u
#define LOAD_PIN_SCK 2u
#define LOAD_PIN_MOSI 3u

static void init_output(uint pin) {
    gpio_init(pin); // drives low once it is an output
    gpio_set_dir(pin, GPIO_OUT);
}

static void set_power(bool on) {
    if (on) {
        gpio_put(BRIDGE_PIN_FPGA_EN, 1);
        gpio_put(BRIDGE_PIN_FPGA_PWR, 1);
    } else {
        gpio_put(BRIDGE_PIN_FPGA_PWR, 0);
        gpio_put(BRIDGE_PIN_FPGA_EN, 0);
    }
}

int bridge_load_fpga(const uint8_t *data, size_t len) {
    if (data == NULL || len == 0) {
        return BRIDGE_ERR_ARG;
    }
    if (bridge_initialized()) {
        return BRIDGE_ERR_BUSY;
    }

    spi_init(LOAD_SPI, LOAD_BAUDRATE);
    spi_set_format(LOAD_SPI, 8, SPI_CPOL_0, SPI_CPHA_0, SPI_MSB_FIRST);
    gpio_set_function(LOAD_PIN_MISO, GPIO_FUNC_SPI);
    gpio_set_function(LOAD_PIN_SCK, GPIO_FUNC_SPI);
    gpio_set_function(LOAD_PIN_MOSI, GPIO_FUNC_SPI);
    init_output(BRIDGE_PIN_FPGA_PWR);
    init_output(BRIDGE_PIN_FPGA_EN);
    init_output(LOAD_PIN_SS);

    // Power off.
    set_power(false);
    sleep_ms(500);

    // Power on with SS low.
    gpio_put(LOAD_PIN_SS, 0);
    gpio_put(BRIDGE_PIN_FPGA_EN, 0);
    gpio_put(BRIDGE_PIN_FPGA_PWR, 0);
    sleep_ms(100);
    set_power(true);
    sleep_ms(100);

    // Pulse SS, then send the whole image with SS held low.
    gpio_put(LOAD_PIN_SS, 1);
    sleep_ms(2);
    gpio_put(LOAD_PIN_SS, 0);
    spi_write_blocking(LOAD_SPI, data, len);
    gpio_put(LOAD_PIN_SS, 1);
    sleep_ms(100);

    // Hand SPI back; SS, PWR and EN keep being driven high.
    spi_deinit(LOAD_SPI);
    gpio_deinit(LOAD_PIN_MISO);
    gpio_deinit(LOAD_PIN_SCK);
    gpio_deinit(LOAD_PIN_MOSI);
    return BRIDGE_OK;
}

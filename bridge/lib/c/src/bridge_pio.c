// bridge_pio.c -- PIO backend: state machine setup and FIFO transfers.

#include "bridge_internal.h"

#include "hardware/clocks.h"
#include "hardware/gpio.h"

#include "bridge_spi.pio.h"

#define CYCLES_PER_BIT 4u // see bridge_spi.pio
#define FIFO_DEPTH 4u

// The program for the MISO sample position in use (b->miso, never AUTO).
static const pio_program_t *program_for(const bridge_t *b) {
    return b->miso == BRIDGE_MISO_SAMPLE_EARLY ? &bridge_spi_early_program
                                               : &bridge_spi_program;
}

// AUTO: EARLY only for the SCK-synchronous FPGA at 8 MHz or less (measured);
// everything else, including the original FPGA, reads LATE. An explicit
// setting always wins.
static bridge_miso_sample_t resolve_miso(const bridge_config_t *c, uint actual) {
    if (c->miso_sample != BRIDGE_MISO_SAMPLE_AUTO) {
        return c->miso_sample;
    }
    return c->sck_sync && actual <= BRIDGE_SCK_SYNC_EARLY_MAX_BAUDRATE
               ? BRIDGE_MISO_SAMPLE_EARLY
               : BRIDGE_MISO_SAMPLE_LATE;
}

int bridge_pio_init(bridge_t *b) {
    const bridge_config_t *c = &b->cfg;
    uint32_t sys_hz = clock_get_hz(clk_sys);

    // 16.8 fixed point divider, rounded up: never faster than requested.
    uint64_t den = (uint64_t)CYCLES_PER_BIT * c->baudrate;
    uint64_t div256 = ((uint64_t)sys_hz * 256u + den - 1u) / den;
    if (div256 < 256u || div256 > 0xffffffu) {
        return BRIDGE_ERR_ARG;
    }

    // the frequency actually produced decides AUTO
    b->baudrate = (uint)((uint64_t)sys_hz * 256u / (CYCLES_PER_BIT * div256));
    b->miso = resolve_miso(c, b->baudrate);

    uint offset;
    if (!pio_claim_free_sm_and_add_program(program_for(b), &b->pio,
                                           &b->pio_sm, &offset)) {
        return BRIDGE_ERR_NO_PIO;
    }
    b->pio_offset = offset;

    pio_sm_config sm = b->miso == BRIDGE_MISO_SAMPLE_EARLY
                           ? bridge_spi_early_program_get_default_config(offset)
                           : bridge_spi_program_get_default_config(offset);
    sm_config_set_out_pins(&sm, c->pin_mosi, 1);
    sm_config_set_in_pins(&sm, c->pin_miso);
    sm_config_set_sideset_pins(&sm, c->pin_sck);
    // shift left (MSB first), autopull / autopush every 8 bits
    sm_config_set_out_shift(&sm, false, true, 8);
    sm_config_set_in_shift(&sm, false, true, 8);
    sm_config_set_clkdiv_int_frac8(&sm, (uint32_t)(div256 >> 8),
                                   (uint8_t)(div256 & 0xffu));

    // SCK and MOSI low and driven before the pins are handed to the PIO.
    uint32_t outputs = (1u << c->pin_sck) | (1u << c->pin_mosi);
    pio_sm_set_pins_with_mask(b->pio, b->pio_sm, 0, outputs);
    pio_sm_set_pindirs_with_mask(b->pio, b->pio_sm, outputs,
                                 outputs | (1u << c->pin_miso));
    pio_gpio_init(b->pio, c->pin_sck);
    pio_gpio_init(b->pio, c->pin_mosi);
    pio_gpio_init(b->pio, c->pin_miso);

    pio_sm_init(b->pio, b->pio_sm, offset, &sm); // also clears the FIFOs
    pio_sm_set_enabled(b->pio, b->pio_sm, true); // waits at "out" for data


    // 8-bit DMA accesses: a byte written to TXF appears in all four lanes
    // (so bits 31:24 are shifted out first), a received byte is in bits 7:0.
    b->tx_reg = &b->pio->txf[b->pio_sm];
    b->rx_reg = &b->pio->rxf[b->pio_sm];
    b->dreq_tx = pio_get_dreq(b->pio, b->pio_sm, true);
    b->dreq_rx = pio_get_dreq(b->pio, b->pio_sm, false);
    return BRIDGE_OK;
}

void bridge_pio_deinit(bridge_t *b) {
    pio_sm_set_enabled(b->pio, b->pio_sm, false);
    pio_remove_program_and_unclaim_sm(program_for(b), b->pio, b->pio_sm,
                                      b->pio_offset);
}

// Short frames: feed the FIFOs by hand. With the default (late) layout SCK is
// low again when the last byte shows up in the RX FIFO, because the "in" that
// pushes it also drops SCK. With the early layout the last "in" comes before
// the last rise: SCK is still going through its last High phase (2 PIO
// cycles) when the byte shows up. bridge_frame.c waits for it (guard time,
// or 3 PIO cycles if that is longer) before CS rises.
void bridge_pio_transfer(bridge_t *b, size_t n) {
    size_t sent = 0;
    size_t got = 0;

    while (got < n) {
        // never more in flight than the RX FIFO can hold
        if (sent < n && sent - got < FIFO_DEPTH &&
            !pio_sm_is_tx_fifo_full(b->pio, b->pio_sm)) {
            pio_sm_put(b->pio, b->pio_sm, (uint32_t)b->tx[sent++] << 24);
        }
        if (!pio_sm_is_rx_fifo_empty(b->pio, b->pio_sm)) {
            b->rx[got++] = (uint8_t)pio_sm_get(b->pio, b->pio_sm);
        }
    }
}

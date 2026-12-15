// bridge_frame.c -- one SPI frame: CS handling and the byte transfer.

#include "bridge_internal.h"

#include "hardware/clocks.h"
#include "hardware/dma.h"
#include "hardware/gpio.h"
#include "pico/stdlib.h"

static void cs_select(const bridge_t *b) {
    gpio_put(b->cfg.pin_cs, 0);
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
}

static void cs_release(const bridge_t *b) {
    // The last byte has been received; let SCK return to idle first. With
    // the PIO it already has (see bridge_pio.c), except in the early MISO
    // layout: the last "in" comes before the last rise, SCK is idle again
    // 3 PIO cycles (3/4 bit) later. Wait that long if the guard is shorter
    // (low baudrates), so CS never rises before the last SCK edges.
    while (!b->cfg.use_pio && spi_is_busy(b->cfg.spi)) {
        tight_loop_contents();
    }
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
    if (b->cfg.use_pio && b->miso == BRIDGE_MISO_SAMPLE_EARLY) {
        uint32_t need = (uint32_t)(((uint64_t)clock_get_hz(clk_sys) * 3u) /
                                   (4u * (uint64_t)b->baudrate)) + 1u;
        if (need > BRIDGE_CS_GUARD_CYCLES) {
            busy_wait_at_least_cycles(need - BRIDGE_CS_GUARD_CYCLES);
        }
    }
    gpio_put(b->cfg.pin_cs, 1);
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
    if (b->cfg.cs_hold_us != 0) {
        busy_wait_us_32(b->cfg.cs_hold_us);
    }
}

// Start a full-duplex DMA transfer of n bytes; does not wait.
static void dma_start(bridge_t *b, size_t n) {
    dma_channel_config tx = dma_channel_get_default_config((uint)b->dma_tx);
    channel_config_set_transfer_data_size(&tx, DMA_SIZE_8);
    channel_config_set_dreq(&tx, b->dreq_tx);
    channel_config_set_read_increment(&tx, true);
    channel_config_set_write_increment(&tx, false);
    dma_channel_configure((uint)b->dma_tx, &tx, b->tx_reg, b->tx, n, false);

    dma_channel_config rx = dma_channel_get_default_config((uint)b->dma_rx);
    channel_config_set_transfer_data_size(&rx, DMA_SIZE_8);
    channel_config_set_dreq(&rx, b->dreq_rx);
    channel_config_set_read_increment(&rx, false);
    channel_config_set_write_increment(&rx, true);
    dma_channel_configure((uint)b->dma_rx, &rx, b->rx, b->rx_reg, n, false);

    // Start both together so the receive FIFO cannot overflow.
    dma_start_channel_mask((1u << b->dma_tx) | (1u << b->dma_rx));
}

// RX finishes last, so it marks the end of the whole transfer.
static void dma_wait(const bridge_t *b) {
    dma_channel_wait_for_finish_blocking((uint)b->dma_rx);
}

void bridge_frame_run(bridge_t *b, size_t n, bool use_dma) {
    cs_select(b);
    if (use_dma && b->cfg.use_dma && n >= BRIDGE_DMA_THRESHOLD) {
        dma_start(b, n);
        dma_wait(b);
    } else if (b->cfg.use_pio) {
        bridge_pio_transfer(b, n);
    } else {
        spi_write_read_blocking(b->cfg.spi, b->tx, b->rx, n);
    }
    cs_release(b);
}

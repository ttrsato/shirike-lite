// bridge_frame.c -- one SPI frame: CS handling and the byte transfer.

#include "bridge_internal.h"

#include "hardware/dma.h"
#include "hardware/gpio.h"
#include "pico/stdlib.h"

static void cs_select(const bridge_t *b) {
    gpio_put(b->cfg.pin_cs, 0);
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
}

static void cs_release(const bridge_t *b) {
    // The last byte has been received; let SCK return to idle first.
    while (spi_is_busy(b->cfg.spi)) {
        tight_loop_contents();
    }
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
    gpio_put(b->cfg.pin_cs, 1);
    busy_wait_at_least_cycles(BRIDGE_CS_GUARD_CYCLES);
    if (b->cfg.cs_hold_us != 0) {
        busy_wait_us_32(b->cfg.cs_hold_us);
    }
}

// Start a full-duplex DMA transfer of n bytes; does not wait.
static void dma_start(bridge_t *b, size_t n) {
    spi_inst_t *spi = b->cfg.spi;

    dma_channel_config tx = dma_channel_get_default_config((uint)b->dma_tx);
    channel_config_set_transfer_data_size(&tx, DMA_SIZE_8);
    channel_config_set_dreq(&tx, spi_get_dreq(spi, true));
    channel_config_set_read_increment(&tx, true);
    channel_config_set_write_increment(&tx, false);
    dma_channel_configure((uint)b->dma_tx, &tx, &spi_get_hw(spi)->dr,
                          b->tx, n, false);

    dma_channel_config rx = dma_channel_get_default_config((uint)b->dma_rx);
    channel_config_set_transfer_data_size(&rx, DMA_SIZE_8);
    channel_config_set_dreq(&rx, spi_get_dreq(spi, false));
    channel_config_set_read_increment(&rx, false);
    channel_config_set_write_increment(&rx, true);
    dma_channel_configure((uint)b->dma_rx, &rx, b->rx,
                          &spi_get_hw(spi)->dr, n, false);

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
    } else {
        spi_write_read_blocking(b->cfg.spi, b->tx, b->rx, n);
    }
    cs_release(b);
}

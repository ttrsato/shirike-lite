// bridge.c -- initialization and the stream, mailbox and register calls.

#include "bridge_internal.h"

#include <string.h>

#include "hardware/dma.h"
#include "hardware/gpio.h"

#define CMD_STATUS 0x00u
#define CMD_XFER 0x01u
#define CMD_READ 0x02u
#define CMD_WRITE 0x03u
#define CMD_MBOX 0x10u
#define CMD_REG_WRITE 0x20u // low 5 bits: address
#define CMD_REG_READ 0x40u  // low 5 bits: address

static bool initialized; // only one instance is supported

bool bridge_initialized(void) {
    return initialized;
}

// -- setup -----------------------------------------------------------

static bool pin_usable(uint pin) {
    return pin < NUM_BANK0_GPIOS && pin != BRIDGE_PIN_FPGA_PWR &&
           pin != BRIDGE_PIN_FPGA_EN;
}

static bool config_valid(const bridge_config_t *c) {
    uint max_baudrate =
        !c->use_pio ? BRIDGE_MAX_BAUDRATE
        : c->sck_sync ? BRIDGE_SCK_SYNC_PIO_MAX_BAUDRATE
                      : BRIDGE_PIO_MAX_BAUDRATE;

    return (c->use_pio || c->spi != NULL) &&
           c->baudrate > 0 && c->baudrate <= max_baudrate &&
           (c->miso_sample == BRIDGE_MISO_SAMPLE_AUTO ||
            c->miso_sample == BRIDGE_MISO_SAMPLE_LATE ||
            c->miso_sample == BRIDGE_MISO_SAMPLE_EARLY) &&
           pin_usable(c->pin_miso) && pin_usable(c->pin_cs) &&
           pin_usable(c->pin_sck) && pin_usable(c->pin_mosi) &&
           pin_usable(c->pin_irq) && pin_usable(c->pin_irq_fast) &&
           c->pin_irq != c->pin_irq_fast;
}

static int claim_dma(bridge_t *b) {
    b->dma_tx = dma_claim_unused_channel(false);
    if (b->dma_tx < 0) {
        return BRIDGE_ERR_NO_DMA;
    }
    b->dma_rx = dma_claim_unused_channel(false);
    if (b->dma_rx < 0) {
        dma_channel_unclaim((uint)b->dma_tx);
        return BRIDGE_ERR_NO_DMA;
    }
    return BRIDGE_OK;
}

static void init_irq_pin(uint pin) {
    gpio_init(pin);
    gpio_set_dir(pin, GPIO_IN);
    gpio_pull_up(pin);
}

static void init_cs_pin(uint pin) {
    // CS high before it becomes an output, so no frame starts by accident.
    gpio_init(pin);
    gpio_put(pin, 1);
    gpio_set_dir(pin, GPIO_OUT);
}

static void init_spi(bridge_t *b) {
    const bridge_config_t *c = &b->cfg;

    b->baudrate = spi_init(c->spi, c->baudrate);
    spi_set_format(c->spi, 8, SPI_CPOL_0, SPI_CPHA_0, SPI_MSB_FIRST);
    gpio_set_function(c->pin_miso, GPIO_FUNC_SPI);
    gpio_set_function(c->pin_sck, GPIO_FUNC_SPI);
    gpio_set_function(c->pin_mosi, GPIO_FUNC_SPI);

    b->tx_reg = &spi_get_hw(c->spi)->dr;
    b->rx_reg = &spi_get_hw(c->spi)->dr;
    b->dreq_tx = spi_get_dreq(c->spi, true);
    b->dreq_rx = spi_get_dreq(c->spi, false);
}

static void release_dma(bridge_t *b) {
    if (b->dma_tx >= 0) {
        dma_channel_unclaim((uint)b->dma_tx);
        dma_channel_unclaim((uint)b->dma_rx);
    }
}

int bridge_init(bridge_t *b, const bridge_config_t *cfg) {
    if (b == NULL || cfg == NULL || !config_valid(cfg)) {
        return BRIDGE_ERR_ARG;
    }
    if (initialized) {
        return BRIDGE_ERR_BUSY;
    }

    memset(b, 0, sizeof(*b));
    b->cfg = *cfg;
    b->dma_tx = -1;
    b->dma_rx = -1;
    if (cfg->use_dma) {
        int err = claim_dma(b);
        if (err != BRIDGE_OK) {
            return err;
        }
    }

    init_cs_pin(b->cfg.pin_cs);
    if (b->cfg.use_pio) {
        int err = bridge_pio_init(b);
        if (err != BRIDGE_OK) {
            release_dma(b);
            return err;
        }
    } else {
        init_spi(b);
    }
    init_irq_pin(b->cfg.pin_irq);
    init_irq_pin(b->cfg.pin_irq_fast);
    b->irq_rx.pin = b->cfg.pin_irq;
    b->irq_event.pin = b->cfg.pin_irq_fast;
    bridge_irq_init(b);

    b->magic = BRIDGE_MAGIC;
    initialized = true;
    return BRIDGE_OK;
}

int bridge_deinit(bridge_t *b) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    bridge_irq_deinit(b);
    release_dma(b);
    if (b->cfg.use_pio) {
        bridge_pio_deinit(b);
    } else {
        spi_deinit(b->cfg.spi);
    }
    gpio_deinit(b->cfg.pin_miso);
    gpio_deinit(b->cfg.pin_sck);
    gpio_deinit(b->cfg.pin_mosi);

    b->magic = 0;
    initialized = false;
    return BRIDGE_OK;
}

// -- header + payload frames -----------------------------------------

// Run one frame. payload == NULL sends zeros. The response payload is left
// in b->rx + 2 until the next frame.
static void frame(bridge_t *b, uint8_t cmd, const uint8_t *payload,
                  size_t len, bool use_dma) {
    b->tx[0] = cmd;
    b->tx[1] = (uint8_t)len;
    if (payload != NULL) {
        memcpy(&b->tx[2], payload, len);
    } else {
        memset(&b->tx[2], 0, len);
    }
    bridge_frame_run(b, len + 2, use_dma);
    b->last_status = b->rx[0];
    b->last_tx_avail = b->rx[1];
}

// Split a stream transfer into frames. in == NULL sends zeros, out == NULL
// discards the response.
static int stream(bridge_t *b, uint8_t cmd, const uint8_t *in, uint8_t *out,
                  size_t len) {
    size_t off = 0;

    while (off < len) {
        size_t chunk = len - off;
        if (chunk > BRIDGE_MAX_PAYLOAD) {
            chunk = BRIDGE_MAX_PAYLOAD;
        }
        frame(b, cmd, in != NULL ? in + off : NULL, chunk, true);
        if (out != NULL) {
            memcpy(out + off, &b->rx[2], chunk);
        }
        off += chunk;
    }
    return BRIDGE_OK;
}

// -- stream channel --------------------------------------------------

int bridge_write(bridge_t *b, const uint8_t *data, size_t len) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if (data == NULL && len != 0) {
        return BRIDGE_ERR_ARG;
    }
    return stream(b, CMD_WRITE, data, NULL, len);
}

int bridge_read(bridge_t *b, uint8_t *out, size_t n) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if (out == NULL && n != 0) {
        return BRIDGE_ERR_ARG;
    }
    return stream(b, CMD_READ, NULL, out, n);
}

int bridge_xfer(bridge_t *b, const uint8_t *in, uint8_t *out, size_t len) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if ((in == NULL || out == NULL) && len != 0) {
        return BRIDGE_ERR_ARG;
    }
    return stream(b, CMD_XFER, in, out, len);
}

int bridge_status(bridge_t *b, uint8_t *status, uint8_t *tx_avail) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    frame(b, CMD_STATUS, NULL, 0, false);
    if (status != NULL) {
        *status = b->last_status;
    }
    if (tx_avail != NULL) {
        *tx_avail = b->last_tx_avail;
    }
    return BRIDGE_OK;
}

// -- mailbox channel -------------------------------------------------

int bridge_mbox(bridge_t *b, const uint8_t in[4], uint8_t out[4]) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if (in == NULL || out == NULL) {
        return BRIDGE_ERR_ARG;
    }
    frame(b, CMD_MBOX, in, 4, false);
    memcpy(out, &b->rx[2], 4);
    return BRIDGE_OK;
}

// -- register channel (cmd+addr / data frames) -----------------------
// Conventional FPGA: 2 bytes, the value comes back in byte 2. SCK-synchronous
// FPGA (sck_sync): 3 bytes, byte 2 is a dummy (its response is STATUS) and the
// value comes back in byte 3 (data is sent in byte 3 as well).
static uint8_t reg_frame(bridge_t *b, uint8_t cmd_addr, uint8_t data) {
    size_t n = b->cfg.sck_sync ? 3 : 2;

    b->tx[0] = cmd_addr;
    b->tx[1] = b->cfg.sck_sync ? 0 : data;
    b->tx[2] = data; // used by the 3-byte frame only
    bridge_frame_run(b, n, false);
    b->last_status = b->rx[0];
    b->last_tx_avail = 0; // not reported by register frames
    return b->rx[n - 1];
}

int bridge_reg_write(bridge_t *b, uint addr, uint8_t data, uint8_t *old_out) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if (addr >= BRIDGE_REG_COUNT) {
        return BRIDGE_ERR_ARG;
    }
    uint8_t old = reg_frame(b, (uint8_t)(CMD_REG_WRITE | addr), data);
    if (old_out != NULL) {
        *old_out = old;
    }
    return BRIDGE_OK;
}

int bridge_reg_read(bridge_t *b, uint addr, uint8_t *data_out) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    if (addr >= BRIDGE_REG_COUNT || data_out == NULL) {
        return BRIDGE_ERR_ARG;
    }
    *data_out = reg_frame(b, (uint8_t)(CMD_REG_READ | addr), 0);
    return BRIDGE_OK;
}

uint8_t bridge_last_status(const bridge_t *b) {
    return bridge_ready(b) ? b->last_status : 0;
}

bridge_miso_sample_t bridge_miso_sample(const bridge_t *b) {
    return bridge_ready(b) ? b->miso : BRIDGE_MISO_SAMPLE_AUTO;
}

uint bridge_baudrate(const bridge_t *b) {
    return bridge_ready(b) ? b->baudrate : 0;
}

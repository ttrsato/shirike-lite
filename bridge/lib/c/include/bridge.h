// bridge.h -- Shrike-lite bridge library for RP2040 (Pico SDK)
// Protocol v3 (see ../../PROTOCOL.md): three channels over one SPI link --
// stream (burst frames), mailbox (fixed 4-byte round trip) and register
// (2-byte cmd+addr/data frames, 3 bytes with sck_sync). Counterpart of ../../rp2040/bridge.py.
//
// All transfers block until the frame is finished. The interrupt handler
// only sets a flag; callbacks run from bridge_poll() in the main loop, so
// they may call any bridge function.
//
// Limits: one bridge instance, used from one core (the core that called
// bridge_init() receives the GPIO interrupts).
//
// IMPORTANT: disable UART stdio in your application, with
//   pico_enable_stdio_uart(<target> 0)
// The Pico SDK enables it by default on UART0, whose GP0 (TX) and GP1 (RX)
// are MISO and CS here, so the signals can collide. Use USB stdio only.
// This applies to any C application on this board.

#ifndef BRIDGE_H
#define BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hardware/pio.h"
#include "hardware/spi.h"
#include "pico/types.h"

#ifdef __cplusplus
extern "C" {
#endif

// -- error codes -----------------------------------------------------
// Functions returning int give BRIDGE_OK (or a count) on success and one
// of these negative values on failure.
enum {
    BRIDGE_OK = 0,
    BRIDGE_ERR_ARG = -1,             // bad argument or configuration
    BRIDGE_ERR_NO_DMA = -2,          // two DMA channels were not available
    BRIDGE_ERR_NOT_INIT = -3,        // bridge_init() has not succeeded
    BRIDGE_ERR_BUSY = -4,            // an instance is already initialized
    BRIDGE_ERR_NO_PIO = -5,          // no free PIO state machine / space
};

// -- constants -------------------------------------------------------
#define BRIDGE_MAX_PAYLOAD 255
#define BRIDGE_FRAME_SIZE (BRIDGE_MAX_PAYLOAD + 2)
#define BRIDGE_MAX_BAUDRATE 8000000u
// Maximum baudrate with use_pio, below BRIDGE_MAX_BAUDRATE: on hardware an
// exact 8 MHz from the PIO gave data errors (cause not isolated), while
// 7.8125 MHz was error free.
#define BRIDGE_PIO_MAX_BAUDRATE 7812500u
// Maximum baudrate with use_pio when the FPGA has the SCK-synchronous front
// end (bridge_config_t.sck_sync). 25 MHz is the measured limit of that front
// end (SCK_SYNC=1 of the FPGA core, hardware measurement of 2026-12-15, 255
// bytes x 400 frames error free; 31.25 MHz failed in both MISO sample
// positions). The PIO itself could go to clk_sys / 4 = 31.25 MHz at 125 MHz,
// but that is no longer offered. The name is kept: it is "the" maximum for
// sck_sync and renaming would break code that already uses it.
#define BRIDGE_SCK_SYNC_PIO_MAX_BAUDRATE 25000000u
// With sck_sync and BRIDGE_MISO_SAMPLE_AUTO, the actual SCK frequency up to
// this value (inclusive) reads MISO EARLY, above it LATE. Measured: EARLY
// works at 8 MHz and below, LATE at 15.625 MHz and above; the exact boundary
// between 8 and 15.625 MHz is not measured.
#define BRIDGE_SCK_SYNC_EARLY_MAX_BAUDRATE 8000000u
#define BRIDGE_REG_COUNT 32

// Stream frames of at least this many bytes (header included) use DMA.
#ifndef BRIDGE_DMA_THRESHOLD
#define BRIDGE_DMA_THRESHOLD 32
#endif

// CPU cycles to wait around each CS edge. The FPGA synchronizes CS with its
// 50 MHz clock and needs a few clocks before the first SCK edge
// (see ../../fpga/spi_target.v). 32 cycles is about 256 ns at 125 MHz.
#ifndef BRIDGE_CS_GUARD_CYCLES
#define BRIDGE_CS_GUARD_CYCLES 32
#endif

// Where the PIO backend reads MISO (use_pio only), relative to the SCK edges.
//   LATE  : "in" at the end of the High phase. Suits the original FPGA (50 MHz
//           sampling, MISO changes 20-60 ns after the SCK fall) and, at
//           15.625 MHz and above, the SCK-synchronous FPGA.
//   EARLY : "in" right after "out", before the rise. The SCK-synchronous FPGA
//           changes MISO shortly after the SCK rise and wants it read just
//           before the next rise; measured to work at 8 MHz and below.
//   AUTO  : (default) LATE, except with sck_sync and an actual SCK frequency of
//           BRIDGE_SCK_SYNC_EARLY_MAX_BAUDRATE or less, which gives EARLY.
// An explicit LATE / EARLY always wins over AUTO. bridge_miso_sample() gives
// the position in use.
typedef enum {
    BRIDGE_MISO_SAMPLE_AUTO = 0,
    BRIDGE_MISO_SAMPLE_LATE = 1,
    BRIDGE_MISO_SAMPLE_EARLY = 2,
} bridge_miso_sample_t;

// -- configuration ---------------------------------------------------
typedef struct {
    spi_inst_t *spi;     // SPI instance matching the pins below (not use_pio)
    uint baudrate;       // Hz, at most BRIDGE_MAX_BAUDRATE, with use_pio
                         // BRIDGE_PIO_MAX_BAUDRATE (6 MHz advised), with
                         // use_pio and sck_sync
                         // BRIDGE_SCK_SYNC_PIO_MAX_BAUDRATE
    uint pin_miso;
    uint pin_cs;         // driven as a plain GPIO
    uint pin_sck;
    uint pin_mosi;
    uint pin_irq;        // irq_n: stream TX data waiting (active low)
    uint pin_irq_fast;   // irq_fast_n: mailbox event (active low)
    bool use_dma;        // use DMA for long stream frames
    uint32_t cs_hold_us; // extra time CS stays high after every frame
    bool use_pio;        // drive SPI from a PIO state machine: no gap
                         // between bytes, so streams are faster
    // Settings for the SCK-synchronous FPGA front end (SCK_SYNC=1 of the
    // FPGA core). The defaults are the original behaviour; set sck_sync only
    // when the FPGA was built with SCK_SYNC=1.
    bool sck_sync;       // raise the use_pio limit to
                         // BRIDGE_SCK_SYNC_PIO_MAX_BAUDRATE and send register
                         // frames as 3 bytes (the API does not change)
    bridge_miso_sample_t miso_sample; // use_pio only, default AUTO
} bridge_config_t;

// GP12 (PWR) and GP13 (EN) belong to the FPGA loader and are rejected.
#define BRIDGE_CONFIG_DEFAULT { \
    .spi = spi0,                \
    .baudrate = 4000000u,       \
    .pin_miso = 0,              \
    .pin_cs = 1,                \
    .pin_sck = 2,               \
    .pin_mosi = 3,              \
    .pin_irq = 15,              \
    .pin_irq_fast = 14,         \
    .use_dma = true,            \
    .cs_hold_us = 0,            \
    .use_pio = false,           \
    .sck_sync = false,          \
    .miso_sample = BRIDGE_MISO_SAMPLE_AUTO, \
}

// -- instance --------------------------------------------------------
typedef struct bridge bridge_t;
typedef void (*bridge_callback_t)(bridge_t *b, void *user);

// State of one interrupt line (private).
typedef struct {
    uint pin;
    bridge_callback_t callback;
    void *user;
    volatile bool pending;
} bridge_irq_line_t;

// The caller provides the storage; treat every member as private.
struct bridge {
    uint32_t magic; // set by bridge_init(); marks a usable instance
    bridge_config_t cfg;
    int dma_tx;
    int dma_rx;
    uint baudrate; // actual SCK frequency in Hz
    bridge_miso_sample_t miso; // MISO sample position in use (never AUTO)
    // where the transfer backend takes and returns bytes
    volatile void *tx_reg;
    const volatile void *rx_reg;
    uint dreq_tx;
    uint dreq_rx;
    PIO pio; // use_pio only
    uint pio_sm;
    uint pio_offset;
    uint8_t tx[BRIDGE_FRAME_SIZE];
    uint8_t rx[BRIDGE_FRAME_SIZE];
    uint8_t last_status;
    uint8_t last_tx_avail; // 0 or 1, not a byte count
    bridge_irq_line_t irq_rx;
    bridge_irq_line_t irq_event;
};

// Set up SPI (or a PIO state machine), GPIO, the interrupt handler and, if
// cfg->use_dma, two DMA channels. Call once, or again after bridge_deinit().
int bridge_init(bridge_t *b, const bridge_config_t *cfg);

// Release SPI or the PIO, the DMA channels and the interrupt handler, so bridge_init()
// can be called again (also with other settings). Callbacks are dropped. CS
// stays driven high and PWR/EN are not touched: the FPGA keeps running.
int bridge_deinit(bridge_t *b);

// Power-cycle the FPGA and load a bitstream (.bin contents) into it, like
// shrike.flash() of the MicroPython firmware. Takes about 1 s. Call before
// bridge_init(); returns BRIDGE_ERR_BUSY afterwards. Uses the board's fixed
// wiring: spi0 on GP0-3, EN on GP13, PWR on GP12. PWR and EN stay high and
// CS stays high on return; SPI is released.
// BRIDGE_OK only means the data was sent: check STATUS after bridge_init().
int bridge_load_fpga(const uint8_t *data, size_t len);

// -- stream channel --------------------------------------------------
// Data is split into frames of up to 255 bytes. Bytes the FPGA user logic
// cannot take in time are dropped (STATUS bit4); bytes it cannot supply in
// time read as 0x00 (STATUS bit3 on the next frame).
int bridge_write(bridge_t *b, const uint8_t *data, size_t len);
int bridge_read(bridge_t *b, uint8_t *out, size_t n);
// Full duplex. in and out may be the same buffer.
int bridge_xfer(bridge_t *b, const uint8_t *in, uint8_t *out, size_t len);

// Read STATUS and clear the sticky bits. Either pointer may be NULL.
int bridge_status(bridge_t *b, uint8_t *status, uint8_t *tx_avail);

// -- mailbox channel -------------------------------------------------
// The response is what the FPGA presented before this frame started.
int bridge_mbox(bridge_t *b, const uint8_t in[4], uint8_t out[4]);

// -- register channel ------------------------------------------------
// addr is 0-31. old_out (previous value) may be NULL. The frame is 2 bytes,
// or 3 bytes with sck_sync (the library takes care of it).
int bridge_reg_write(bridge_t *b, uint addr, uint8_t data, uint8_t *old_out);
int bridge_reg_read(bridge_t *b, uint addr, uint8_t *data_out);

// STATUS byte of the most recent frame of any kind (0 before the first).
uint8_t bridge_last_status(const bridge_t *b);

// MISO sample position in use (LATE or EARLY, AUTO resolved), or AUTO before
// initialization. Only meaningful with use_pio.
bridge_miso_sample_t bridge_miso_sample(const bridge_t *b);

// SCK frequency actually set by bridge_init() in Hz (at most the requested
// one), or 0 before initialization.
uint bridge_baudrate(const bridge_t *b);

// -- interrupts ------------------------------------------------------
// Register a callback (NULL to remove it). A callback fires on a falling
// edge; if the line is already low at registration, the next bridge_poll()
// dispatches it.
void bridge_on_rx(bridge_t *b, bridge_callback_t cb, void *user);
void bridge_on_event(bridge_t *b, bridge_callback_t cb, void *user);
// Run pending callbacks and re-arm. A line still low after its callback is
// dispatched again by the next call. Returns the number of callbacks run.
int bridge_poll(bridge_t *b);

#ifdef __cplusplus
}
#endif

#endif // BRIDGE_H

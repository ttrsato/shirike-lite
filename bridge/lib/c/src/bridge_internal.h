// bridge_internal.h -- shared between the library's source files.

#ifndef BRIDGE_INTERNAL_H
#define BRIDGE_INTERNAL_H

#include "bridge.h"

#define BRIDGE_MAGIC 0x42524447u // "BRDG"

// Reserved for bridge_load_fpga().
#define BRIDGE_PIN_FPGA_PWR 12u
#define BRIDGE_PIN_FPGA_EN 13u

static inline bool bridge_ready(const bridge_t *b) {
    return b != NULL && b->magic == BRIDGE_MAGIC;
}

// bridge_frame.c: run one frame of n bytes from b->tx into b->rx, CS
// included. use_dma allows DMA for frames of BRIDGE_DMA_THRESHOLD or more.
void bridge_frame_run(bridge_t *b, size_t n, bool use_dma);

// bridge_pio.c: set up / release the state machine (use_pio), and run a
// short transfer of n bytes from b->tx into b->rx (CS is the caller's).
int bridge_pio_init(bridge_t *b);
void bridge_pio_deinit(bridge_t *b);
void bridge_pio_transfer(bridge_t *b, size_t n);

// bridge.c: true once bridge_init() has succeeded.
bool bridge_initialized(void);

// bridge_irq.c: install the GPIO handler for the two interrupt lines.
void bridge_irq_init(bridge_t *b);

// bridge_irq.c: mask both lines and remove the handler.
void bridge_irq_deinit(bridge_t *b);

#endif // BRIDGE_INTERNAL_H

// stub.c -- implementation of pico_stub.h: logs calls, models the data path.
#include "pico_stub.h"

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

uint8_t (*stub_resp)(const uint8_t *tx, size_t i);
uint32_t stub_sys_hz = 125000000u;
int stub_pin_level[NUM_BANK0_GPIOS];
unsigned long stub_cycles;
spi_inst_t stub_spi0 = {.id = 0}, stub_spi1 = {.id = 1};
pio_hw_t stub_pio0_hw, stub_pio1_hw;

static uint8_t frame_tx[300];
static size_t frame_n;
static int dma_next;
static struct { const volatile void *r; volatile void *w; uint32_t n; } dma_tx, dma_rx;
static int dma_tx_ch = -1, dma_rx_ch = -1;
static uint8_t pio_rxq[8];
static int pio_rx_n;
static void (*irq_handler)(void);
static uint32_t irq_event[NUM_BANK0_GPIOS];

void stub_log(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    putchar('\n');
}

void stub_reset(void) {
    frame_n = 0; dma_next = 0; pio_rx_n = 0; stub_cycles = 0;
    memset(stub_pin_level, 0, sizeof(stub_pin_level));
}

// one byte goes through the (model of the) FPGA
static uint8_t byte_through(uint8_t t) {
    uint8_t r;
    if (frame_n < sizeof(frame_tx)) {
        frame_tx[frame_n] = t;
    }
    r = stub_resp != NULL ? stub_resp(frame_tx, frame_n) : 0;
    frame_n++;
    return r;
}

uint32_t clock_get_hz(clock_handle_t c) { (void)c; return stub_sys_hz; }
void busy_wait_at_least_cycles(uint32_t n) { stub_cycles += n; stub_log("wait_cycles %u", n); }
void busy_wait_us_32(uint32_t us) { stub_log("wait_us %u", us); }
void sleep_ms(uint32_t ms) { stub_log("sleep_ms %u", ms); }

void gpio_init(uint p) { stub_log("gpio_init %u", p); }
void gpio_deinit(uint p) { stub_log("gpio_deinit %u", p); }
void gpio_set_dir(uint p, bool o) { stub_log("gpio_dir %u %d", p, o); }
void gpio_put(uint p, bool v) {
    stub_log("gpio_put %u %d", p, v);
    if (p == 1 && !v) { frame_n = 0; }     // CS fall starts a frame
    stub_pin_level[p] = v;
}
bool gpio_get(uint p) { return stub_pin_level[p] != 0; }
void gpio_pull_up(uint p) { stub_log("gpio_pull_up %u", p); stub_pin_level[p] = 1; }
void gpio_set_function(uint p, uint f) { stub_log("gpio_func %u %u", p, f); }
void gpio_set_irq_enabled(uint p, uint32_t e, bool en) { stub_log("irq_enable %u %u %d", p, e, en); }
uint32_t gpio_get_irq_event_mask(uint p) { return irq_event[p]; }
void gpio_acknowledge_irq(uint p, uint32_t e) { irq_event[p] &= ~e; }
void gpio_add_raw_irq_handler_masked(uint32_t m, void (*h)(void)) { stub_log("irq_add %x", m); irq_handler = h; }
void gpio_remove_raw_irq_handler_masked(uint32_t m, void (*h)(void)) { (void)h; stub_log("irq_remove %x", m); irq_handler = NULL; }
void irq_set_enabled(uint n, bool en) { stub_log("irq_set_enabled %u %d", n, en); }
void stub_fire_gpio_irq(uint pin) {
    irq_event[pin] |= GPIO_IRQ_EDGE_FALL;
    stub_pin_level[pin] = 0;
    if (irq_handler) irq_handler();
}

uint spi_init(spi_inst_t *s, uint b) {
    stub_log("spi_init %d %u", s->id, b);
    // like the SDK: nearest even prescale / postdiv, never above the request
    uint32_t peri = 125000000u, prescale, postdiv;
    for (prescale = 2; prescale <= 254; prescale += 2)
        if (peri < (prescale + 2) * 256ull * b) break;
    for (postdiv = 256; postdiv > 1; postdiv--)
        if (peri / (prescale * (postdiv - 1)) > b) break;
    return peri / (prescale * postdiv);
}
void spi_deinit(spi_inst_t *s) { stub_log("spi_deinit %d", s->id); }
void spi_set_format(spi_inst_t *s, uint b, int a, int c, int o) { stub_log("spi_format %d %u %d %d %d", s->id, b, a, c, o); }
uint spi_get_dreq(spi_inst_t *s, bool tx) { return 16u + 2u * (uint)s->id + (tx ? 0u : 1u); }
bool spi_is_busy(spi_inst_t *s) { (void)s; return false; }
int spi_write_read_blocking(spi_inst_t *s, const uint8_t *tx, uint8_t *rx, size_t n) {
    stub_log("spi_xfer %d n=%zu", s->id, n);
    for (size_t i = 0; i < n; i++) { rx[i] = byte_through(tx[i]); }
    return (int)n;
}
int spi_write_blocking(spi_inst_t *s, const uint8_t *tx, size_t n) {
    stub_log("spi_write %d n=%zu", s->id, n);
    (void)tx;
    return (int)n;
}

int dma_claim_unused_channel(bool r) { (void)r; return dma_next++; }
void dma_channel_unclaim(uint c) { stub_log("dma_unclaim %u", c); }
dma_channel_config dma_channel_get_default_config(uint c) { dma_channel_config d = {c}; return d; }
void channel_config_set_transfer_data_size(dma_channel_config *c, int s) { (void)c; (void)s; }
void channel_config_set_dreq(dma_channel_config *c, uint d) { c->tx = d; }
void channel_config_set_read_increment(dma_channel_config *c, bool b) { (void)c; (void)b; }
void channel_config_set_write_increment(dma_channel_config *c, bool b) { (void)c; (void)b; }
void dma_channel_configure(uint ch, const dma_channel_config *c, volatile void *w,
                           const volatile void *r, uint32_t n, bool s) {
    stub_log("dma_cfg ch=%u dreq=%u n=%u", ch, c->tx, n);
    (void)s;
    if (r == (const volatile void *)&stub_spi0.hw.dr || r == (const volatile void *)&stub_spi1.hw.dr ||
        r == (const volatile void *)&stub_pio0_hw.rxf[0] || r == (const volatile void *)&stub_pio0_hw.rxf[1] ||
        r == (const volatile void *)&stub_pio0_hw.rxf[2] || r == (const volatile void *)&stub_pio0_hw.rxf[3] ||
        r == (const volatile void *)&stub_pio1_hw.rxf[0] || r == (const volatile void *)&stub_pio1_hw.rxf[1] ||
        r == (const volatile void *)&stub_pio1_hw.rxf[2] || r == (const volatile void *)&stub_pio1_hw.rxf[3]) {
        dma_rx.w = w; dma_rx.n = n; dma_rx_ch = (int)ch;     // peripheral -> memory
    } else {
        dma_tx.r = r; dma_tx.n = n; dma_tx_ch = (int)ch;     // memory -> peripheral
    }
}
void dma_start_channel_mask(uint32_t m) {
    stub_log("dma_start %x", m);
    for (uint32_t i = 0; i < dma_tx.n; i++) {
        ((uint8_t *)dma_rx.w)[i] = byte_through(((const uint8_t *)dma_tx.r)[i]);
    }
}
void dma_channel_wait_for_finish_blocking(uint c) { stub_log("dma_wait %u", c); }

pio_sm_config pio_get_default_sm_config(void) { pio_sm_config c; memset(&c, 0, sizeof(c)); return c; }
void sm_config_set_wrap(pio_sm_config *c, uint lo, uint hi) { c->wrap_lo = (int)lo; c->wrap_hi = (int)hi; }
void sm_config_set_sideset(pio_sm_config *c, uint b, bool o, bool p) { (void)c; (void)b; (void)o; (void)p; }
void sm_config_set_out_pins(pio_sm_config *c, uint b, uint n) { c->out_pin = b; (void)n; }
void sm_config_set_in_pins(pio_sm_config *c, uint b) { c->in_pin = b; }
void sm_config_set_sideset_pins(pio_sm_config *c, uint b) { c->side_pin = b; }
void sm_config_set_out_shift(pio_sm_config *c, bool r, bool a, uint t) { (void)c; (void)r; (void)a; (void)t; }
void sm_config_set_in_shift(pio_sm_config *c, bool r, bool a, uint t) { (void)c; (void)r; (void)a; (void)t; }
void sm_config_set_clkdiv_int_frac8(pio_sm_config *c, uint32_t i, uint8_t f) { c->clkdiv = (i << 8) | f; }
bool pio_claim_free_sm_and_add_program(const pio_program_t *p, PIO *pio, uint *sm, uint *off) {
    stub_log("pio_add_program len=%u ins=%04x,%04x,%04x", p->length, p->instructions[0], p->instructions[1], p->instructions[2]);
    *pio = pio0; *sm = 0; *off = 5;
    return true;
}
void pio_remove_program_and_unclaim_sm(const pio_program_t *p, PIO pio, uint sm, uint off) {
    (void)pio; (void)sm;
    stub_log("pio_remove_program len=%u ins=%04x,%04x,%04x off=%u", p->length, p->instructions[0], p->instructions[1], p->instructions[2], off);
}
void pio_sm_set_pins_with_mask(PIO p, uint s, uint32_t v, uint32_t m) { (void)p; (void)s; stub_log("pio_pins %x %x", v, m); }
void pio_sm_set_pindirs_with_mask(PIO p, uint s, uint32_t v, uint32_t m) { (void)p; (void)s; stub_log("pio_pindirs %x %x", v, m); }
void pio_gpio_init(PIO p, uint pin) { (void)p; stub_log("pio_gpio_init %u", pin); }
void pio_sm_init(PIO p, uint s, uint off, const pio_sm_config *c) {
    (void)p; (void)s;
    stub_log("pio_sm_init off=%u clkdiv=%u.%u wrap=%d..%d pins out=%u in=%u side=%u", off, c->clkdiv >> 8,
             c->clkdiv & 0xff, c->wrap_lo, c->wrap_hi, c->out_pin, c->in_pin, c->side_pin);
}
void pio_sm_set_enabled(PIO p, uint s, bool e) { (void)p; (void)s; stub_log("pio_enable %d", e); }
uint pio_get_dreq(PIO p, uint s, bool tx) { (void)p; (void)s; return tx ? 0u : 4u; }
bool pio_sm_is_tx_fifo_full(PIO p, uint s) { (void)p; (void)s; return false; }
bool pio_sm_is_rx_fifo_empty(PIO p, uint s) { (void)p; (void)s; return pio_rx_n == 0; }
void pio_sm_put(PIO p, uint s, uint32_t v) {
    (void)p; (void)s;
    pio_rxq[pio_rx_n++] = byte_through((uint8_t)(v >> 24));
}
uint32_t pio_sm_get(PIO p, uint s) {
    (void)p; (void)s;
    uint8_t v = pio_rxq[0];
    memmove(pio_rxq, pio_rxq + 1, (size_t)(--pio_rx_n));
    return v;
}

// pico_stub.h -- minimal Pico SDK stand-in for the host test of the bridge
// library. Every hardware call is logged as one text line (see stub.c);
// the SPI / PIO / DMA data path calls stub_resp() for each byte instead.
#ifndef PICO_STUB_H
#define PICO_STUB_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef unsigned int uint;
#define NUM_BANK0_GPIOS 30
#define count_of(a) (sizeof(a) / sizeof((a)[0]))

// -- test hooks (stub.c) ----------------------------------------------
void stub_log(const char *fmt, ...);
// response byte i of the frame whose MOSI bytes so far are tx[0..i]
extern uint8_t (*stub_resp)(const uint8_t *tx, size_t i);
extern uint32_t stub_sys_hz;
extern int stub_pin_level[NUM_BANK0_GPIOS];
extern unsigned long stub_cycles; // total busy_wait cycles requested
void stub_reset(void);
void stub_fire_gpio_irq(uint pin);

// -- pico/stdlib, hardware/clocks -------------------------------------
typedef int clock_handle_t;
#define clk_sys 5
uint32_t clock_get_hz(clock_handle_t c);
void busy_wait_at_least_cycles(uint32_t n);
void busy_wait_us_32(uint32_t us);
void sleep_ms(uint32_t ms);
static inline void tight_loop_contents(void) {}

// -- hardware/gpio ----------------------------------------------------
#define GPIO_IN 0
#define GPIO_OUT 1
#define GPIO_FUNC_SPI 1
#define GPIO_IRQ_EDGE_FALL 4u
#define IO_IRQ_BANK0 13
void gpio_init(uint pin);
void gpio_deinit(uint pin);
void gpio_set_dir(uint pin, bool out);
void gpio_put(uint pin, bool v);
bool gpio_get(uint pin);
void gpio_pull_up(uint pin);
void gpio_set_function(uint pin, uint fn);
void gpio_set_irq_enabled(uint pin, uint32_t ev, bool en);
uint32_t gpio_get_irq_event_mask(uint pin);
void gpio_acknowledge_irq(uint pin, uint32_t ev);
void gpio_add_raw_irq_handler_masked(uint32_t mask, void (*h)(void));
void gpio_remove_raw_irq_handler_masked(uint32_t mask, void (*h)(void));
void irq_set_enabled(uint n, bool en);

// -- hardware/spi -----------------------------------------------------
typedef struct { uint32_t dr; } spi_hw_t;
typedef struct { int id; spi_hw_t hw; } spi_inst_t;
extern spi_inst_t stub_spi0, stub_spi1;
#define spi0 (&stub_spi0)
#define spi1 (&stub_spi1)
#define SPI_CPOL_0 0
#define SPI_CPHA_0 0
#define SPI_MSB_FIRST 0
uint spi_init(spi_inst_t *s, uint baud);
void spi_deinit(spi_inst_t *s);
void spi_set_format(spi_inst_t *s, uint bits, int cpol, int cpha, int order);
static inline spi_hw_t *spi_get_hw(spi_inst_t *s) { return &s->hw; }
uint spi_get_dreq(spi_inst_t *s, bool tx);
bool spi_is_busy(spi_inst_t *s);
int spi_write_read_blocking(spi_inst_t *s, const uint8_t *tx, uint8_t *rx,
                            size_t n);
int spi_write_blocking(spi_inst_t *s, const uint8_t *tx, size_t n);

// -- hardware/dma -----------------------------------------------------
typedef struct { uint tx; } dma_channel_config;
#define DMA_SIZE_8 0
int dma_claim_unused_channel(bool required);
void dma_channel_unclaim(uint ch);
dma_channel_config dma_channel_get_default_config(uint ch);
void channel_config_set_transfer_data_size(dma_channel_config *c, int s);
void channel_config_set_dreq(dma_channel_config *c, uint dreq);
void channel_config_set_read_increment(dma_channel_config *c, bool b);
void channel_config_set_write_increment(dma_channel_config *c, bool b);
void dma_channel_configure(uint ch, const dma_channel_config *c, volatile void *w,
                           const volatile void *r, uint32_t n, bool start);
void dma_start_channel_mask(uint32_t mask);
void dma_channel_wait_for_finish_blocking(uint ch);

// -- hardware/pio -----------------------------------------------------
typedef struct { uint32_t txf[4]; uint32_t rxf[4]; } pio_hw_t;
typedef pio_hw_t *PIO;
extern pio_hw_t stub_pio0_hw, stub_pio1_hw;
#define pio0 (&stub_pio0_hw)
#define pio1 (&stub_pio1_hw)
struct pio_program {
    const uint16_t *instructions;
    uint8_t length;
    int8_t origin;
    uint8_t pio_version;
};
typedef struct pio_program pio_program_t;
typedef struct { int wrap_lo, wrap_hi; uint clkdiv; uint out_pin, in_pin, side_pin; } pio_sm_config;
pio_sm_config pio_get_default_sm_config(void);
void sm_config_set_wrap(pio_sm_config *c, uint lo, uint hi);
void sm_config_set_sideset(pio_sm_config *c, uint bits, bool opt, bool pindirs);
void sm_config_set_out_pins(pio_sm_config *c, uint base, uint n);
void sm_config_set_in_pins(pio_sm_config *c, uint base);
void sm_config_set_sideset_pins(pio_sm_config *c, uint base);
void sm_config_set_out_shift(pio_sm_config *c, bool right, bool autopull, uint thr);
void sm_config_set_in_shift(pio_sm_config *c, bool right, bool autopush, uint thr);
void sm_config_set_clkdiv_int_frac8(pio_sm_config *c, uint32_t i, uint8_t f);
bool pio_claim_free_sm_and_add_program(const pio_program_t *p, PIO *pio, uint *sm, uint *off);
void pio_remove_program_and_unclaim_sm(const pio_program_t *p, PIO pio, uint sm, uint off);
void pio_sm_set_pins_with_mask(PIO pio, uint sm, uint32_t v, uint32_t mask);
void pio_sm_set_pindirs_with_mask(PIO pio, uint sm, uint32_t v, uint32_t mask);
void pio_gpio_init(PIO pio, uint pin);
void pio_sm_init(PIO pio, uint sm, uint off, const pio_sm_config *c);
void pio_sm_set_enabled(PIO pio, uint sm, bool en);
uint pio_get_dreq(PIO pio, uint sm, bool tx);
bool pio_sm_is_tx_fifo_full(PIO pio, uint sm);
bool pio_sm_is_rx_fifo_empty(PIO pio, uint sm);
void pio_sm_put(PIO pio, uint sm, uint32_t v);
uint32_t pio_sm_get(PIO pio, uint sm);

#define PICO_ERROR_TIMEOUT (-1)
#endif

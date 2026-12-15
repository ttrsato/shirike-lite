// main.c -- hardware test of the bridge C library on the loopback design
// (stream echoed with a 2-byte delay, mailbox answers value + 1, 8
// registers). Conditions follow the MicroPython tests in ../rp2040.
// Output goes to USB serial; the run ends with DONE, 'r' runs it again.

#include <inttypes.h>
#include <stdio.h>
#include <string.h>

#include "hardware/gpio.h"
#include "pico/stdio_usb.h"
#include "pico/stdlib.h"

#include "bridge.h"
#include "bitstream.h"

#define PIN_LED 4
#define PIN_IRQ 15
#define PIN_IRQ_FAST 14
#define FRAMES 400
#define LEN BRIDGE_MAX_PAYLOAD
#define LATENCY_N 1000

static bridge_t bridge;
static int failures;

// Backend used by setup(), and the suffix that marks the lines of the PIO
// block (empty for the original SPI items, so their lines do not change).
static bool use_pio;
static const char *tag = "";

static const char *ok(bool pass) {
    if (!pass) {
        failures++;
    }
    return pass ? "OK" : "NG";
}

// (Re)initialize the library with the given settings.
static bool setup(uint baudrate, bool use_dma) {
    bridge_config_t cfg = BRIDGE_CONFIG_DEFAULT;
    cfg.baudrate = baudrate;
    cfg.use_dma = use_dma;
    cfg.use_pio = use_pio;
    bridge_deinit(&bridge); // does nothing before the first init
    int rc = bridge_init(&bridge, &cfg);
    if (rc != BRIDGE_OK) {
        printf("init NG rc=%d%s\n", rc, tag);
        failures++;
    }
    return rc == BRIDGE_OK;
}

static void put32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static uint32_t get32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 |
           (uint32_t)p[2] << 8 | p[3];
}

static uint32_t mbox32(uint32_t value) {
    uint8_t in[4], out[4] = {0};
    put32(in, value);
    bridge_mbox(&bridge, in, out);
    return get32(out);
}

// -- 1. load ----------------------------------------------------------

static bool test_load(void) {
    bridge_deinit(&bridge); // loading is only allowed before init

    uint64_t t0 = time_us_64();
    int rc = bridge_load_fpga(bitstream, sizeof(bitstream));
    uint64_t dt = time_us_64() - t0;
    printf("1.load rc=%d bytes=%u time=%" PRIu64 " us %s\n", rc,
           (unsigned)sizeof(bitstream), dt, ok(rc == BRIDGE_OK));
    sleep_ms(100);

    if (!setup(4000000, true)) {
        return false;
    }
    uint8_t st = 0, avail = 0;
    bridge_status(&bridge, &st, &avail);
    bool version_ok = (st & 7) == 3;
    printf("1.status status=%02x avail=%u version=%u %s\n", st, avail, st & 7,
           ok(version_ok));
    printf("1.baudrate requested=4000000 actual=%u\n",
           bridge_baudrate(&bridge));
    return version_ok;
}

// -- 3. interrupts (first: irq_fast_n stays low after any mailbox) ----

static int event_count;
static int rx_count;
static uint64_t first_us;
static uint8_t rx_bytes[2];

static void on_event(bridge_t *b, void *user) {
    (void)b;
    (void)user;
    if (event_count++ == 0) {
        first_us = time_us_64();
    }
}

static void on_rx(bridge_t *b, void *user) {
    (void)user;
    if (rx_count++ == 0) {
        first_us = time_us_64();
        bridge_read(b, rx_bytes, sizeof(rx_bytes)); // API call in callback
    }
}

// Poll until *count is non-zero or 1 s has passed.
static bool poll_until(const int *count) {
    uint64_t end = time_us_64() + 1000000;
    while (*count == 0 && time_us_64() < end) {
        bridge_poll(&bridge);
    }
    return *count != 0;
}

static void test_irq(void) {
    // irq_fast_n: edge case, the line is high at registration
    int level = gpio_get(PIN_IRQ_FAST);
    event_count = 0;
    bridge_on_event(&bridge, on_event, NULL);
    int early = bridge_poll(&bridge);
    uint64_t t0 = time_us_64();
    mbox32(0x12345678);
    bool fired = poll_until(&event_count);
    printf("3.on_event edge gp14_before=%d early_dispatch=%d fired=%d "
           "latency=%" PRIu64 " us %s\n",
           level, early, fired, fired ? first_us - t0 : 0,
           ok(level == 1 && early == 0 && fired));
    bridge_on_event(&bridge, NULL, NULL);

    // irq_fast_n is still low now: registration alone must dispatch
    level = gpio_get(PIN_IRQ_FAST);
    event_count = 0;
    bridge_on_event(&bridge, on_event, NULL);
    int n = bridge_poll(&bridge);
    printf("3.on_event level gp14_before=%d dispatched=%d %s\n", level, n,
           ok(level == 0 && n == 1));
    bridge_on_event(&bridge, NULL, NULL);

    // irq_n: echoed bytes waiting in the TX holding register
    uint8_t drain[2];
    bridge_read(&bridge, drain, sizeof(drain));
    level = gpio_get(PIN_IRQ);
    rx_count = 0;
    memset(rx_bytes, 0, sizeof(rx_bytes));
    bridge_on_rx(&bridge, on_rx, NULL);
    early = bridge_poll(&bridge);
    const uint8_t data[2] = {0xab, 0xcd};
    t0 = time_us_64();
    bridge_write(&bridge, data, sizeof(data));
    fired = poll_until(&rx_count);
    bridge_poll(&bridge);
    printf("3.on_rx edge gp15_before=%d early_dispatch=%d fired=%d "
           "latency=%" PRIu64 " us read=%02x%02x gp15_after=%d count=%d %s\n",
           level, early, fired, fired ? first_us - t0 : 0, rx_bytes[0],
           rx_bytes[1], gpio_get(PIN_IRQ), rx_count,
           ok(level == 1 && early == 0 && fired && rx_bytes[0] == 0xab &&
              rx_bytes[1] == 0xcd));
    bridge_on_rx(&bridge, NULL, NULL);
}

// -- 2. mailbox and register pass-through ------------------------------

static void test_mbox_reg(void) {
    const int n = 100;
    int errors = 0;
    uint32_t prev = 0x12345678;

    mbox32(prev); // prime: the answer to a value arrives one frame later
    for (int i = 0; i < n; i++) {
        uint32_t value = 0x01020304u * (uint32_t)i + 0x80000001u;
        uint32_t got = mbox32(value);
        if (got != prev + 1 && errors++ == 0) {
            printf("2.mbox first_mismatch i=%d expected=%08" PRIx32
                   " got=%08" PRIx32 "%s\n", i, prev + 1, got, tag);
        }
        prev = value;
    }
    printf("2.mbox back_to_back n=%d errors=%d %s%s\n", n, errors,
           ok(errors == 0), tag);

    uint8_t shadow[8];
    errors = 0;
    for (uint a = 0; a < 8; a++) {
        shadow[a] = 0;
        bridge_reg_write(&bridge, a, 0, NULL);
    }
    for (int i = 0; i < n; i++) {
        for (uint a = 0; a < 8; a++) {
            uint8_t value = (uint8_t)(i * 37 + a * 11 + 1);
            uint8_t old = 0, got = 0;
            bridge_reg_write(&bridge, a, value, &old);
            bridge_reg_read(&bridge, a, &got);
            if ((old != shadow[a] || got != value) && errors++ == 0) {
                printf("2.reg first_mismatch i=%d addr=%u old expected=%02x "
                       "got=%02x new expected=%02x got=%02x%s\n",
                       i, a, shadow[a], old, value, got, tag);
            }
            shadow[a] = value;
        }
    }
    // all 8 registers must still hold their own value
    for (uint a = 0; a < 8; a++) {
        uint8_t got = 0;
        bridge_reg_read(&bridge, a, &got);
        errors += got != shadow[a];
    }
    printf("2.reg write_read n=%d errors=%d %s%s\n", n * 8, errors,
           ok(errors == 0), tag);
}

// -- 4, 7. stream -------------------------------------------------------

static void test_stream(const char *item, uint baud, bool use_dma) {
    static uint8_t pat[LEN], resp[LEN], drain[2];

    if (!setup(baud, use_dma)) {
        return;
    }
    printf("%s start requested=%u actual=%u dma=%d%s\n", item, baud,
           bridge_baudrate(&bridge), use_dma, tag);
    sleep_ms(10); // let USB output drain before timing

    for (int i = 0; i < LEN; i++) {
        pat[i] = (uint8_t)i;
    }
    bridge_read(&bridge, drain, sizeof(drain));
    bridge_status(&bridge, NULL, NULL); // clear sticky bits

    int errors = 0, head_errors = 0, ovf = 0, udr = 0;
    int bad_frame = -1, bad_pos = 0, bad_exp = 0, bad_got = 0;
    uint64_t t0 = time_us_64();
    for (int f = 0; f < FRAMES; f++) {
        bridge_xfer(&bridge, pat, resp, LEN);
        // STATUS describes the frames before this one
        if (f >= 2) {
            uint8_t st = bridge_last_status(&bridge);
            ovf += (st >> 4) & 1;
            udr += (st >> 3) & 1;
        }
        if (f == 0) {
            continue;
        }
        // 2-byte echo delay, same check as the MicroPython test
        if (memcmp(&resp[2], pat, LEN - 2) != 0) {
            errors++;
            if (bad_frame < 0) {
                int i = 0;
                while (resp[2 + i] == pat[i]) {
                    i++;
                }
                bad_frame = f;
                bad_pos = i + 2;
                bad_exp = pat[i];
                bad_got = resp[2 + i];
            }
        }
        // the first 2 bytes are the tail of the previous frame
        head_errors += resp[0] != pat[LEN - 2] || resp[1] != pat[LEN - 1];
    }
    uint64_t dt = time_us_64() - t0;
    uint8_t st = 0;
    bridge_status(&bridge, &st, NULL);

    // errors is comparable with MicroPython; head is an additional check
    const char *body = ok(errors == 0);
    const char *head = ok(head_errors == 0);
    printf("%s baud=%u dma=%d frames=%d bytes=%d errors=%d %s "
           "head_errors=%d %s %.1f kB/s ovf_frames=%d udr_frames=%d "
           "final_status=%02x%s\n",
           item, bridge_baudrate(&bridge), use_dma, FRAMES, FRAMES * LEN,
           errors, body, head_errors, head,
           FRAMES * LEN * 1000.0 / (double)dt, ovf, udr, st, tag);
    if (bad_frame >= 0) {
        printf("%s first_mismatch frame=%d pos=%d expected=%02x got=%02x%s\n",
               item, bad_frame, bad_pos, bad_exp, bad_got, tag);
    }
}

// -- 5, 6. latency ------------------------------------------------------

static void test_latency(const char *mbox_item, const char *reg_item,
                         uint baud) {
    if (!setup(baud, true)) {
        return;
    }
    uint actual = bridge_baudrate(&bridge);
    sleep_ms(10);

    int errors = 0;
    mbox32(0x12345678); // prime
    uint64_t t0 = time_us_64();
    for (int i = 0; i < LATENCY_N; i++) {
        errors += mbox32(0x12345678) != 0x12345679u;
    }
    uint64_t dt = time_us_64() - t0;
    printf("%s baud=%u n=%d avg=%.2f us errors=%d %s%s\n", mbox_item,
           actual, LATENCY_N, (double)dt / LATENCY_N, errors, ok(errors == 0),
           tag);

    errors = 0;
    bridge_reg_write(&bridge, 5, 0x5a, NULL);
    t0 = time_us_64();
    for (int i = 0; i < LATENCY_N; i++) {
        uint8_t got = 0;
        bridge_reg_read(&bridge, 5, &got);
        errors += got != 0x5a;
    }
    dt = time_us_64() - t0;
    printf("%s baud=%u n=%d avg=%.2f us errors=%d %s%s\n", reg_item, actual,
           LATENCY_N, (double)dt / LATENCY_N, errors, ok(errors == 0), tag);
}

// -- 8-10. PIO backend --------------------------------------------------

// An exact 8 MHz is above the PIO limit and must be refused.
static void test_pio_limit(void) {
    bridge_config_t cfg = BRIDGE_CONFIG_DEFAULT;
    cfg.baudrate = 8000000;
    cfg.use_pio = true;
    bridge_deinit(&bridge);
    int rc = bridge_init(&bridge, &cfg);
    printf("8.pio_limit requested=8000000 rc=%d %s pio=1\n", rc,
           ok(rc == BRIDGE_ERR_ARG));
    bridge_deinit(&bridge); // in case it was accepted
}

static void test_pio(void) {
    // 7812500 is what the SPI peripheral gives for "8 MHz", and the highest
    // rate the PIO backend accepts
    static const uint bauds[] = {4000000, 6000000, 7812500};

    test_pio_limit();
    use_pio = true;
    tag = " pio=1";
    if (setup(6000000, true)) {
        test_mbox_reg();
        for (size_t i = 0; i < count_of(bauds); i++) {
            test_stream("8.pio_sweep", bauds[i], true);
        }
        test_latency("9.pio_mbox_latency", "10.pio_reg_latency", 6000000);
        test_latency("9.pio_mbox_latency", "10.pio_reg_latency", 7812500);
    }

    // switching back to the SPI peripheral must still work
    use_pio = false;
    tag = " pio=0 after_pio";
    if (setup(6000000, true)) {
        test_mbox_reg();
    }
    tag = "";
}

// ------------------------------------------------------------------------

static void run_all(void) {
    static const uint bauds[] = {1000000, 2000000, 4000000, 6000000, 8000000};

    failures = 0;
    use_pio = false; // items 1-7 use the SPI peripheral
    tag = "";
    printf("\n=== bridge C hardware test ===\n");
    printf("bitstream_sha1=%s\n", BITSTREAM_SHA1);
    printf("dma_threshold=%d cs_guard_cycles=%d clk_sys=%d Hz\n",
           BRIDGE_DMA_THRESHOLD, BRIDGE_CS_GUARD_CYCLES, SYS_CLK_HZ);

    if (!test_load()) {
        printf("ABORT: FPGA does not answer with protocol version 3\n");
    } else {
        test_irq();
        test_mbox_reg();
        for (size_t i = 0; i < count_of(bauds); i++) {
            test_stream("4.sweep", bauds[i], true);
        }
        test_latency("5.mbox_latency", "6.reg_latency", 6000000);
        test_latency("5.mbox_latency", "6.reg_latency", 8000000);
        test_stream("7.dma_on", 6000000, true);
        test_stream("7.dma_off", 6000000, false);
        test_pio();
    }
    printf("failures=%d\n", failures);
    printf("DONE\n");
}

int main(void) {
    stdio_init_all();
    gpio_init(PIN_LED);
    gpio_set_dir(PIN_LED, GPIO_OUT);

    // Start only once a terminal is open; the LED blinks until then.
    while (!stdio_usb_connected()) {
        gpio_xor_mask(1u << PIN_LED);
        sleep_ms(250);
    }
    sleep_ms(500);

    while (true) {
        gpio_put(PIN_LED, 1);
        run_all();
        gpio_put(PIN_LED, 0);
        while (getchar_timeout_us(0) != PICO_ERROR_TIMEOUT) {
        } // drop keys typed during the run
        while (getchar_timeout_us(1000000) != 'r') {
        }
    }
}

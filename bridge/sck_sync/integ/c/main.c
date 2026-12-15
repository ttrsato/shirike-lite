// main.c -- measurement of the integrated SCK-synchronous bridge FPGA
// (sck_sync_int.bin: SCK_SYNC=1, stream + MBOX + REG + STATUS).
// Every output line starts with "SCKINT", so it cannot be mixed up with
// bridge_hwtest ("<n>.").
// For each SCK frequency (8 / 15.625 / 20.833 / 25 MHz) it runs:
//   status   STATUS after reset
//   stream   echo check, 255 bytes x 400 frames, with TWO timings:
//            xfer_only = only the bridge_xfer() calls are timed,
//            with_verify = the whole loop, the memcmp of every frame included
//            (the difference is the checking cost; the fixed cost per frame is
//            xfer_only per frame minus the time of the bits on the wire)
//   mbox     round trip: correctness and latency (1000 calls, average)
//   reg      all 32 addresses write / read-back check, latency (1000, average)
//   irq      on_event (irq_fast_n) and on_rx (irq_n) callbacks fire
// MISO sample position: AUTO (EARLY at 8 MHz, LATE above), printed per step.
// The FPGA keeps only REG_BITS bits per register (resource limit of the test
// top: 32 registers x 8 bit do not fit with all channels): the checks mask the data accordingly.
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
#ifndef REG_BITS
#define REG_BITS 6 // data bits per register in sck_sync_int.bin
#endif
#define REG_MASK ((1u << REG_BITS) - 1u)

static bridge_t bridge;
static int failures;

static const char *ok(bool pass) {
    if (!pass) {
        failures++;
    }
    return pass ? "OK" : "NG";
}

static const char *layout_name(bridge_miso_sample_t l) {
    return l == BRIDGE_MISO_SAMPLE_EARLY ? "early" : "late";
}

static bool setup(uint baudrate) {
    bridge_config_t cfg = BRIDGE_CONFIG_DEFAULT;
    cfg.baudrate = baudrate;
    cfg.use_pio = true;
    cfg.use_dma = true;
    cfg.sck_sync = true; // 3-byte REG frames, 25 MHz limit, AUTO sample position
    bridge_deinit(&bridge); // does nothing before the first init
    int rc = bridge_init(&bridge, &cfg);
    if (rc != BRIDGE_OK) {
        printf("SCKINT init NG rc=%d requested=%u\n", rc, baudrate);
        failures++;
    }
    return rc == BRIDGE_OK;
}

static bool load(void) {
    bridge_deinit(&bridge); // loading is only allowed before init
    uint64_t t0 = time_us_64();
    int rc = bridge_load_fpga(bitstream, sizeof(bitstream));
    uint64_t dt = time_us_64() - t0;
    printf("SCKINT load rc=%d bytes=%u time=%" PRIu64 " us %s\n", rc,
           (unsigned)sizeof(bitstream), dt, ok(rc == BRIDGE_OK));
    sleep_ms(100);
    return rc == BRIDGE_OK;
}

// -- helpers -------------------------------------------------------------

// MBOX with a 32-bit value (big endian); returns the response.
static uint32_t mbox32(uint32_t v) {
    uint8_t in[4] = {(uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8),
                     (uint8_t)v};
    uint8_t out[4];
    bridge_mbox(&bridge, in, out);
    return ((uint32_t)out[0] << 24) | ((uint32_t)out[1] << 16) |
           ((uint32_t)out[2] << 8) | out[3];
}

// -- measurements --------------------------------------------------------

static void test_status(uint actual) {
    static uint8_t drain[2];
    // the tail of the previous step's last frame is still in the FPGA
    bridge_read(&bridge, drain, sizeof(drain));
    bridge_status(&bridge, NULL, NULL); // clear sticky bits
    uint8_t st = 0, av = 0;
    bridge_status(&bridge, &st, &av);
    printf("SCKINT status baud=%u status=%02x avail=%u %s\n", actual, st, av,
           ok(st == 0x43 && av == 0));
}

static void test_stream(uint actual) {
    static uint8_t pat[LEN], resp[LEN];

    for (int i = 0; i < LEN; i++) {
        pat[i] = (uint8_t)i;
    }
    int errors = 0, head_errors = 0, ovf = 0, udr = 0;
    int bad_frame = -1, bad_pos = 0, bad_exp = 0, bad_got = 0;
    uint64_t xfer_us = 0;
    uint64_t t_all = time_us_64();
    for (int f = 0; f < FRAMES; f++) {
        uint64_t t0 = time_us_64();
        bridge_xfer(&bridge, pat, resp, LEN);
        xfer_us += time_us_64() - t0; // only the transfer is timed here
        if (f >= 2) {                 // STATUS describes the frames before this one
            uint8_t st = bridge_last_status(&bridge);
            ovf += (st >> 4) & 1;
            udr += (st >> 3) & 1;
        }
        if (f == 0) {
            continue;
        }
        // 2-byte echo delay: resp[2..] = pat[0..LEN-3]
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
    uint64_t all_us = time_us_64() - t_all;
    uint8_t st = 0;
    bridge_status(&bridge, &st, NULL);

    double bytes = (double)FRAMES * LEN;
    double wire_us = (double)(LEN + 2) * 8.0 * 1e6 / (double)actual; // bits of one frame
    double frame_us = (double)xfer_us / FRAMES;
    printf("SCKINT stream baud=%u frames=%d bytes=%d errors=%d %s "
           "head_errors=%d %s ovf_frames=%d udr_frames=%d final_status=%02x\n",
           actual, FRAMES, (int)bytes, errors, ok(errors == 0), head_errors,
           ok(head_errors == 0), ovf, udr, st);
    printf("SCKINT timing baud=%u xfer_only=%.1f kB/s with_verify=%.1f kB/s "
           "xfer_only_per_frame=%.1f us with_verify_per_frame=%.1f us "
           "wire_per_frame=%.1f us fixed_per_frame=%.1f us\n",
           actual, bytes * 1000.0 / (double)xfer_us,
           bytes * 1000.0 / (double)all_us, frame_us, (double)all_us / FRAMES,
           wire_us, frame_us - wire_us);
    if (bad_frame >= 0) {
        printf("SCKINT first_mismatch baud=%u frame=%d pos=%d expected=%02x "
               "got=%02x\n", actual, bad_frame, bad_pos, bad_exp, bad_got);
    }
}

static void test_mbox(uint actual) {
    int errors = 0;
    uint32_t prev = 0x12345678;

    mbox32(prev); // prime: the answer to a value arrives one frame later
    for (int i = 0; i < 100; i++) {
        uint32_t value = 0x01020304u * (uint32_t)i + 0x80000001u;
        errors += mbox32(value) != prev; // the FPGA answers with the previous value
        prev = value;
    }
    printf("SCKINT mbox_check baud=%u n=100 errors=%d %s\n", actual, errors,
           ok(errors == 0));

    errors = 0;
    mbox32(0x12345678);
    uint64_t t0 = time_us_64();
    for (int i = 0; i < LATENCY_N; i++) {
        errors += mbox32(0x12345678) != 0x12345678u;
    }
    uint64_t dt = time_us_64() - t0;
    printf("SCKINT mbox_latency baud=%u n=%d avg=%.2f us errors=%d %s\n", actual,
           LATENCY_N, (double)dt / LATENCY_N, errors, ok(errors == 0));
}

static void test_reg(uint actual) {
    uint8_t shadow[BRIDGE_REG_COUNT];
    int errors = 0, first_addr = -1;

    memset(shadow, 0, sizeof(shadow));
    for (uint a = 0; a < BRIDGE_REG_COUNT; a++) {
        bridge_reg_write(&bridge, a, 0, NULL); // known state
    }
    for (int pass = 0; pass < 3; pass++) {
        for (uint a = 0; a < BRIDGE_REG_COUNT; a++) {
            uint8_t value = (uint8_t)(a * 37u + 11u + (uint)pass * 101u);
            uint8_t old = 0xee;
            bridge_reg_write(&bridge, a, value, &old);
            if (old != shadow[a]) {
                errors += 1;
                first_addr = first_addr < 0 ? (int)a : first_addr;
            }
            shadow[a] = value & REG_MASK; // bits above REG_BITS are not stored
        }
        for (int a = BRIDGE_REG_COUNT - 1; a >= 0; a--) {
            uint8_t got = 0xee;
            bridge_reg_read(&bridge, (uint)a, &got);
            if (got != shadow[a]) {
                errors += 1;
                first_addr = first_addr < 0 ? a : first_addr;
            }
        }
    }
    printf("SCKINT reg_check baud=%u addresses=%d passes=3 data_bits=%d "
           "errors=%d first_bad_addr=%d %s\n", actual, BRIDGE_REG_COUNT,
           REG_BITS, errors, first_addr, ok(errors == 0));

    errors = 0;
    bridge_reg_write(&bridge, 5, 0x5a, NULL);
    uint64_t t0 = time_us_64();
    for (int i = 0; i < LATENCY_N; i++) {
        uint8_t got = 0;
        bridge_reg_read(&bridge, 5, &got);
        errors += got != (0x5a & REG_MASK);
    }
    uint64_t dt = time_us_64() - t0;
    printf("SCKINT reg_read_latency baud=%u n=%d avg=%.2f us errors=%d %s\n",
           actual, LATENCY_N, (double)dt / LATENCY_N, errors, ok(errors == 0));
    errors = 0;
    t0 = time_us_64();
    for (int i = 0; i < LATENCY_N; i++) {
        uint8_t old = 0;
        bridge_reg_write(&bridge, 5, (uint8_t)(i & 1 ? 0x2a : 0x15), &old);
        errors += i > 0 && old != ((i & 1 ? 0x15 : 0x2a) & REG_MASK);
    }
    dt = time_us_64() - t0;
    printf("SCKINT reg_write_latency baud=%u n=%d avg=%.2f us errors=%d %s\n",
           actual, LATENCY_N, (double)dt / LATENCY_N, errors, ok(errors == 0));
}

// -- IRQ -----------------------------------------------------------------

static int event_count, rx_count;
static uint8_t rx_bytes[2];

static void on_event(bridge_t *b, void *user) {
    (void)b;
    (void)user;
    event_count++;
}

static void on_rx(bridge_t *b, void *user) {
    (void)user;
    if (rx_count++ == 0) {
        bridge_read(b, rx_bytes, sizeof(rx_bytes)); // API call in a callback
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

static void test_irq(uint actual) {
    // irq_fast_n: an MBOX frame completes -> the FPGA raises the event
    int level = gpio_get(PIN_IRQ_FAST);
    event_count = 0;
    bridge_on_event(&bridge, on_event, NULL);
    mbox32(0x12345678);
    bool fired = poll_until(&event_count);
    printf("SCKINT on_event baud=%u gp14_before=%d fired=%d count=%d %s\n",
           actual, level, fired, event_count, ok(fired));
    bridge_on_event(&bridge, NULL, NULL);

    // irq_n: echoed bytes waiting in the TX holding register
    uint8_t drain[2];
    for (int i = 0; i < 3 && !gpio_get(PIN_IRQ); i++) {
        bridge_read(&bridge, drain, sizeof(drain)); // empty the echo tail
    }
    level = gpio_get(PIN_IRQ);
    rx_count = 0;
    memset(rx_bytes, 0, sizeof(rx_bytes));
    bridge_on_rx(&bridge, on_rx, NULL);
    const uint8_t data[2] = {0xab, 0xcd};
    bridge_write(&bridge, data, sizeof(data));
    fired = poll_until(&rx_count);
    bridge_poll(&bridge);
    printf("SCKINT on_rx baud=%u gp15_before=%d fired=%d read=%02x%02x "
           "gp15_after=%d count=%d %s\n", actual, level, fired, rx_bytes[0],
           rx_bytes[1], gpio_get(PIN_IRQ), rx_count,
           ok(level == 1 && fired && rx_bytes[0] == 0xab &&
              rx_bytes[1] == 0xcd));
    bridge_on_rx(&bridge, NULL, NULL);
}

// -- one step per SCK frequency ------------------------------------------

static void step(uint baud) {
    if (!setup(baud)) {
        return;
    }
    uint actual = bridge_baudrate(&bridge);
    printf("SCKINT step requested=%u actual=%u miso=%s\n", baud, actual,
           layout_name(bridge_miso_sample(&bridge)));
    sleep_ms(10); // let USB output drain before timing
    test_status(actual);
    test_stream(actual);
    sleep_ms(10);
    test_mbox(actual);
    sleep_ms(10);
    test_reg(actual);
    sleep_ms(10);
    test_irq(actual);
}

static void run_all(void) {
    // PIO makes one bit in 4 cycles at clk_sys 125 MHz:
    //   8 MHz (div 3.9), 15.625 MHz (div 2), 20.833 MHz (div 1.5, fractional),
    //   25 MHz (div 1.25, fractional)
    static const uint bauds[] = {8000000, 15625000, 20833334, 25000000};

    failures = 0;
    printf("\n=== SCKINT measurement (sck_sync_int.bin, SCK_SYNC=1, all channels) ===\n");
    printf("SCKINT bitstream_sha1=%s\n", BITSTREAM_SHA1);
    printf("SCKINT cs_guard_cycles=%d clk_sys=%d Hz frames=%d len=%d "
           "reg_data_bits=%d\n", BRIDGE_CS_GUARD_CYCLES, SYS_CLK_HZ, FRAMES, LEN,
           REG_BITS);

    if (!load()) {
        printf("SCKINT ABORT: could not load the bitstream\n");
    } else {
        for (size_t i = 0; i < count_of(bauds); i++) {
            step(bauds[i]);
        }
    }
    bridge_deinit(&bridge);
    printf("SCKINT failures=%d\n", failures);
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

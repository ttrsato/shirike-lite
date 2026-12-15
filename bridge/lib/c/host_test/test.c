// test.c -- host test of the bridge library against the SDK stub.
// Prints the trace of hardware calls and the results. Sections:
//   COMMON  : conventional configurations; the output must not change
//             between library versions (compare with diff).
//   SCKSYNC : sck_sync settings (REG 3-byte frame, 25 MHz limit, automatic
//             MISO sample position), checked with FAIL lines.
// Build the SCKSYNC section out with -DNO_SCKSYNC to run an older library.
#include <stdio.h>
#include <string.h>

#include "bridge.h"
#include "pico_stub.h"

static int fails;
static void check(bool ok, const char *what) {
    if (!ok) { fails++; printf("FAIL %s\n", what); }
}

// ---- model of the FPGA side ----------------------------------------
static uint8_t regs[32];
static bool model_reg3; // REG frames are 3 bytes (SCK-synchronous FPGA)
static uint8_t model(const uint8_t *tx, size_t i) {
    uint8_t cmd = tx[0];
    if (i == 0) return 0x43;
    if ((cmd & 0xe0) == 0x20 || (cmd & 0xe0) == 0x40) {
        uint a = cmd & 0x1f;
        size_t vi = model_reg3 ? 2 : 1;
        if (i == 1 && model_reg3) return 0x43; // byte 2 of a 3-byte frame: STATUS
        if (i == vi) {
            uint8_t old = regs[a];
            if ((cmd & 0xe0) == 0x20) regs[a] = tx[i];
            return old;
        }
        return 0;
    }
    if (i == 1) return 0;
    return (uint8_t)(0xa0 + i);
}

static bridge_t b;
static void cb(bridge_t *x, void *u) { (void)x; stub_log("callback %s", (const char *)u); }

static bridge_config_t cfg_of(uint baud, bool pio, bool dma) {
    bridge_config_t c = BRIDGE_CONFIG_DEFAULT;
    c.baudrate = baud; c.use_pio = pio; c.use_dma = dma;
    return c;
}

static void exercise(const char *name, bridge_config_t c, int expect_rc) {
    printf("== %s ==\n", name);
    stub_reset();
    memset(regs, 0, sizeof(regs));
    int rc = bridge_init(&b, &c);
    printf("init rc=%d\n", rc);
    check(rc == expect_rc, name);
    if (rc != BRIDGE_OK) return;
    printf("baudrate=%u\n", bridge_baudrate(&b));
    uint8_t in[300], out[300], st, av;
    for (size_t i = 0; i < sizeof(in); i++) in[i] = (uint8_t)i;
    bridge_status(&b, &st, &av);
    printf("status %02x %u\n", st, av);
    bridge_write(&b, in, 10);
    bridge_read(&b, out, 10);
    printf("read: %02x %02x last=%02x\n", out[0], out[9], bridge_last_status(&b));
    bridge_xfer(&b, in, out, 300); // two frames, the first uses DMA if enabled
    printf("xfer: %02x %02x %02x\n", out[0], out[254], out[299]);
    uint8_t m[4] = {1, 2, 3, 4}, mo[4];
    bridge_mbox(&b, m, mo);
    printf("mbox: %02x %02x %02x %02x\n", mo[0], mo[1], mo[2], mo[3]);
    uint8_t old = 0xee, rd = 0xee;
    printf("reg_write rc=%d\n", bridge_reg_write(&b, 31, 0x5c, &old));
    printf("reg_write old=%02x\n", old);
    printf("reg_write rc=%d\n", bridge_reg_write(&b, 31, 0x6d, &old));
    printf("reg_write old=%02x\n", old);
    printf("reg_read rc=%d\n", bridge_reg_read(&b, 31, &rd));
    printf("reg_read=%02x\n", rd);
    printf("reg_write bad addr rc=%d\n", bridge_reg_write(&b, 32, 0, NULL));
    printf("reg_read bad addr rc=%d\n", bridge_reg_read(&b, 32, &rd));
    bridge_on_rx(&b, cb, "rx");
    bridge_on_event(&b, cb, "event");
    stub_fire_gpio_irq(15);
    printf("poll=%d\n", bridge_poll(&b));
    printf("deinit rc=%d\n", bridge_deinit(&b));
}

int main(void) {
    bridge_config_t c;
    model_reg3 = false;
    stub_resp = model;

    printf("#### COMMON\n");
    exercise("spi 4MHz dma", cfg_of(4000000, false, true), BRIDGE_OK);
    exercise("spi 8MHz nodma", cfg_of(8000000, false, false), BRIDGE_OK);
    exercise("spi 8.000001MHz rejected", cfg_of(8000001, false, false), BRIDGE_ERR_ARG);
    exercise("pio 7.8125MHz dma", cfg_of(7812500, true, true), BRIDGE_OK);
    exercise("pio 6MHz nodma", cfg_of(6000000, true, false), BRIDGE_OK);
    exercise("pio 7812501 rejected", cfg_of(7812501, true, false), BRIDGE_ERR_ARG);
    exercise("pio 31.25MHz without sck_sync rejected", cfg_of(31250000, true, false), BRIDGE_ERR_ARG);
    c = cfg_of(1000000, true, false);
    c.miso_sample = BRIDGE_MISO_SAMPLE_EARLY;
    exercise("pio 1MHz early (explicit)", c, BRIDGE_OK);
    c = cfg_of(8000001, false, false);
    c.sck_sync = true;
    exercise("spi + sck_sync 8.000001MHz rejected", c, BRIDGE_ERR_ARG);
    c = cfg_of(1000000, true, false);
    c.miso_sample = (bridge_miso_sample_t)9;
    exercise("pio bad miso_sample rejected", c, BRIDGE_ERR_ARG);
    c = cfg_of(1000000, false, false);
    c.pin_cs = 12;
    exercise("bad pin rejected", c, BRIDGE_ERR_ARG);

#ifndef NO_SCKSYNC
    printf("#### SCKSYNC\n");
    model_reg3 = true;
    c = cfg_of(4000000, false, false);
    c.sck_sync = true;
    exercise("spi + sck_sync 4MHz (3-byte REG)", c, BRIDGE_OK);
    // 25 MHz is the limit now; 25,000,001 is rejected
    c = cfg_of(25000000, true, true); c.sck_sync = true;
    exercise("sck_sync pio 25MHz", c, BRIDGE_OK);
    c.baudrate = 25000001;
    exercise("sck_sync pio 25000001 rejected", c, BRIDGE_ERR_ARG);
    c.baudrate = 31250000;
    exercise("sck_sync pio 31.25MHz rejected", c, BRIDGE_ERR_ARG);
    model_reg3 = false;
    c = cfg_of(4000000, true, false);
    exercise("conventional REG stays 2 bytes", c, BRIDGE_OK);
    model_reg3 = true;
    {
        // automatic MISO sample position: actual frequency <= 8 MHz -> EARLY
        static const struct { uint req; bridge_miso_sample_t cfg; bool sck_sync; uint want_baud;
                              bridge_miso_sample_t want; } t[] = {
            {1000000, BRIDGE_MISO_SAMPLE_AUTO, true, 1000000, BRIDGE_MISO_SAMPLE_EARLY},
            {8000000, BRIDGE_MISO_SAMPLE_AUTO, true, 8000000, BRIDGE_MISO_SAMPLE_EARLY},
            {8000001, BRIDGE_MISO_SAMPLE_AUTO, true, 8000000, BRIDGE_MISO_SAMPLE_EARLY}, // actual 8.000000
            {8100000, BRIDGE_MISO_SAMPLE_AUTO, true, 8097165, BRIDGE_MISO_SAMPLE_LATE},
            {15625000, BRIDGE_MISO_SAMPLE_AUTO, true, 15625000, BRIDGE_MISO_SAMPLE_LATE},
            {20833334, BRIDGE_MISO_SAMPLE_AUTO, true, 20833333, BRIDGE_MISO_SAMPLE_LATE},
            {25000000, BRIDGE_MISO_SAMPLE_AUTO, true, 25000000, BRIDGE_MISO_SAMPLE_LATE},
            {4000000, BRIDGE_MISO_SAMPLE_AUTO, false, 4000000, BRIDGE_MISO_SAMPLE_LATE},   // original FPGA
            {4000000, BRIDGE_MISO_SAMPLE_LATE, true, 4000000, BRIDGE_MISO_SAMPLE_LATE},    // explicit wins
            {25000000, BRIDGE_MISO_SAMPLE_EARLY, true, 25000000, BRIDGE_MISO_SAMPLE_EARLY},// explicit wins
        };
        for (size_t k = 0; k < count_of(t); k++) {
            c = cfg_of(t[k].req, true, false);
            c.sck_sync = t[k].sck_sync;
            c.miso_sample = t[k].cfg;
            printf("== auto miso_sample req=%u cfg=%d sck_sync=%d ==\n", t[k].req, (int)t[k].cfg, t[k].sck_sync);
            stub_reset();
            int rc = bridge_init(&b, &c);
            printf("rc=%d baud=%u miso=%d\n", rc, bridge_baudrate(&b), (int)bridge_miso_sample(&b));
            check(rc == BRIDGE_OK && bridge_baudrate(&b) == t[k].want_baud &&
                      bridge_miso_sample(&b) == t[k].want, "auto miso_sample");
            // CS release waits: EARLY waits 3/4 bit when the guard is shorter
            uint8_t st;
            stub_cycles = 0;
            bridge_status(&b, &st, NULL);
            printf("status frame wait cycles=%lu\n", stub_cycles);
            bridge_deinit(&b); // must remove the program that was added
        }
        check(bridge_miso_sample(&b) == BRIDGE_MISO_SAMPLE_AUTO, "miso_sample after deinit");
    }
#endif
    printf("fails=%d\n", fails);
    return fails != 0;
}

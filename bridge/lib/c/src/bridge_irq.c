// bridge_irq.c -- irq_n / irq_fast_n: flag in the handler, work in poll.

#include "bridge_internal.h"

#include "hardware/gpio.h"
#include "hardware/irq.h"

// The raw GPIO handler takes no argument, hence a single instance.
static bridge_t *irq_owner;

// Flag only; no SPI. The line stays masked until bridge_poll() re-arms it.
static void line_isr(bridge_irq_line_t *line) {
    if (gpio_get_irq_event_mask(line->pin) & GPIO_IRQ_EDGE_FALL) {
        gpio_acknowledge_irq(line->pin, GPIO_IRQ_EDGE_FALL);
        gpio_set_irq_enabled(line->pin, GPIO_IRQ_EDGE_FALL, false);
        line->pending = true;
    }
}

static void gpio_isr(void) {
    line_isr(&irq_owner->irq_rx);
    line_isr(&irq_owner->irq_event);
}

void bridge_irq_init(bridge_t *b) {
    irq_owner = b;
    gpio_add_raw_irq_handler_masked(
        (1u << b->irq_rx.pin) | (1u << b->irq_event.pin), gpio_isr);
    irq_set_enabled(IO_IRQ_BANK0, true);
}

static void line_register(bridge_irq_line_t *line, bridge_callback_t cb,
                          void *user);

// IO_IRQ_BANK0 itself stays enabled: other code may be using it.
void bridge_irq_deinit(bridge_t *b) {
    line_register(&b->irq_rx, NULL, NULL);
    line_register(&b->irq_event, NULL, NULL);
    gpio_remove_raw_irq_handler_masked(
        (1u << b->irq_rx.pin) | (1u << b->irq_event.pin), gpio_isr);
    irq_owner = NULL;
}

// gpio_set_irq_enabled() also discards an edge latched while masked.
static void line_arm(const bridge_irq_line_t *line, bool enable) {
    gpio_set_irq_enabled(line->pin, GPIO_IRQ_EDGE_FALL, enable);
}

static void line_register(bridge_irq_line_t *line, bridge_callback_t cb,
                          void *user) {
    line_arm(line, false);
    line->callback = cb;
    line->user = user;
    line->pending = false;
    if (cb != NULL) {
        line_arm(line, true);
        if (!gpio_get(line->pin)) {
            line->pending = true; // already low: there will be no edge
        }
    }
}

static int line_dispatch(bridge_t *b, bridge_irq_line_t *line) {
    int dispatched = 0;

    if (!line->pending) {
        return 0;
    }
    line->pending = false;
    if (line->callback != NULL) {
        line->callback(b, line->user);
        dispatched = 1;
    }
    // The callback may have removed itself.
    if (line->callback != NULL) {
        line_arm(line, true);
        if (!gpio_get(line->pin)) {
            line->pending = true; // still asserted; handle on next poll
        }
    }
    return dispatched;
}

void bridge_on_rx(bridge_t *b, bridge_callback_t cb, void *user) {
    if (bridge_ready(b)) {
        line_register(&b->irq_rx, cb, user);
    }
}

void bridge_on_event(bridge_t *b, bridge_callback_t cb, void *user) {
    if (bridge_ready(b)) {
        line_register(&b->irq_event, cb, user);
    }
}

int bridge_poll(bridge_t *b) {
    if (!bridge_ready(b)) {
        return BRIDGE_ERR_NOT_INIT;
    }
    int dispatched = line_dispatch(b, &b->irq_rx);
    dispatched += line_dispatch(b, &b->irq_event);
    return dispatched;
}

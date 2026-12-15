# test_bridge_mock.py -- CPython mock-SPI framing test for bridge.py
# Run: python3 test_bridge_mock.py   (prints PASS/FAIL)
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bridge import Bridge


class FakePin:
    def __init__(self, value=1):
        self._value = value
        self.handler = None
        self.trigger = None
        self.history = []

    def value(self, v=None):
        if v is None:
            return self._value
        self._value = v
        self.history.append(v)

    def irq(self, handler=None, trigger=None):
        self.handler = handler
        self.trigger = trigger


class FakeSPI:
    """Captures MOSI frames; returns scripted MISO frames in order.
    A scripted frame shorter than MOSI is zero-padded."""

    def __init__(self, scripted_miso):
        self.scripted = list(scripted_miso)
        self.mosi_frames = []

    def write_readinto(self, write_buf, read_buf):
        self.mosi_frames.append(bytes(write_buf))
        resp = self.scripted.pop(0) if self.scripted else b""
        for i in range(len(read_buf)):
            read_buf[i] = resp[i] if i < len(resp) else 0


errors = 0


def check(cond, name):
    global errors
    if not cond:
        errors += 1
        print("FAIL:", name)


def make(scripted):
    spi = FakeSPI(scripted)
    cs = FakePin(1)
    irq = FakePin(1)
    irq_fast = FakePin(1)
    br = Bridge(spi=spi, cs_pin=cs, irq_pin=irq, irq_fast_pin=irq_fast)
    return br, spi, cs, irq, irq_fast


# status()
br, spi, cs, _, _ = make([bytes([0x41, 0x03])])
st, avail = br.status()
check(spi.mosi_frames == [bytes([0x00, 0x00])], "status MOSI")
check((st, avail) == (0x41, 3), "status result")
check(cs.history == [0, 1], "cs toggling")

# write() chunking: 300 bytes -> 255 + 45
br, spi, _, _, _ = make([b"", b""])
br.write(bytes(range(256)) + bytes(44))
check(len(spi.mosi_frames) == 2, "write chunk count")
check(spi.mosi_frames[0][:2] == bytes([0x03, 255]), "write hdr 1")
check(spi.mosi_frames[1][:2] == bytes([0x03, 45]), "write hdr 2")
check(spi.mosi_frames[0][2:] == bytes(range(255)), "write payload 1")

# read()
br, spi, _, _, _ = make([bytes([0xC1, 0x02, 0xA1, 0xA2])])
data = br.read(2)
check(spi.mosi_frames == [bytes([0x02, 0x02, 0, 0])], "read MOSI")
check(data == bytes([0xA1, 0xA2]), "read data")
check(br.last_tx_avail == 2, "read tx_avail")

# xfer()
br, spi, _, _, _ = make([bytes([0x41, 0x02, 0x51, 0x52])])
resp = br.xfer(bytes([0x61, 0x62]))
check(spi.mosi_frames == [bytes([0x01, 0x02, 0x61, 0x62])], "xfer MOSI")
check(resp == bytes([0x51, 0x52]), "xfer resp")

# mbox()
br, spi, _, _, _ = make([bytes([0x41, 0x00, 0xDE, 0xAD, 0xBE, 0xEF])])
resp = br.mbox(bytes([0x11, 0x22, 0x33, 0x44]))
check(spi.mosi_frames == [bytes([0x10, 0x04, 0x11, 0x22, 0x33, 0x44])],
      "mbox MOSI")
check(resp == bytes([0xDE, 0xAD, 0xBE, 0xEF]), "mbox resp")
try:
    br.mbox(b"\x01\x02")
    check(False, "mbox length check")
except ValueError:
    pass

# reg_write / reg_read: conventional 2-byte frames (default)
br, spi, _, _, _ = make([bytes([0x41, 0x7E]), bytes([0x41, 0x7F])])
check(br.reg_write(5, 0x7F) == 0x7E, "reg_write old value")
check(br.reg_read(31) == 0x7F, "reg_read value")
check(spi.mosi_frames == [bytes([0x25, 0x7F]), bytes([0x5F, 0x00])],
      "reg MOSI (2 bytes)")
try:
    br.reg_read(32)
    check(False, "reg addr check")
except ValueError:
    pass

# sck_sync: register frames are 3 bytes, value in byte 3
spi = FakeSPI([bytes([0x41, 0x41, 0x7E]), bytes([0x41, 0x41, 0x7F])])
br = Bridge(spi=spi, cs_pin=FakePin(1), irq_pin=FakePin(1),
            irq_fast_pin=FakePin(1), sck_sync=True)
check(br.reg_write(5, 0x7F) == 0x7E, "sck_sync reg_write old value")
check(br.reg_read(31) == 0x7F, "sck_sync reg_read value")
check(spi.mosi_frames == [bytes([0x25, 0x00, 0x7F]), bytes([0x5F, 0x00, 0x00])],
      "sck_sync reg MOSI (3 bytes)")
check(br.last_status == 0x41, "sck_sync reg status")
# sck_sync leaves the other frames alone
spi = FakeSPI([bytes([0x41, 0x03])])
br = Bridge(spi=spi, cs_pin=FakePin(1), irq_pin=FakePin(1),
            irq_fast_pin=FakePin(1), sck_sync=True)
br.status()
check(spi.mosi_frames == [bytes([0x00, 0x00])], "sck_sync status frame")

# sck_sync baudrate limit (checked only with sck_sync)
for baud, sync, ok in ((25_000_000, True, True), (25_000_001, True, False),
                       (31_250_000, True, False), (31_250_000, False, True)):
    try:
        Bridge(baudrate=baud, spi=FakeSPI([]), cs_pin=FakePin(1),
               irq_pin=FakePin(1), irq_fast_pin=FakePin(1), sck_sync=sync)
        check(ok, "baudrate limit %d sync=%s" % (baud, sync))
    except ValueError:
        check(not ok, "baudrate limit %d sync=%s" % (baud, sync))

# IRQ flag + poll dispatch (handler only sets flag and masks)
br, spi, _, irq, irq_fast = make([])
seen = []
br.on_rx(lambda b: seen.append("rx"))
br.on_event(lambda b: seen.append("event"))
check(irq.handler is not None, "irq armed")
irq.value(0)
irq.handler(irq)  # simulate falling-edge IRQ
check(seen == [], "no callback in IRQ context")
check(irq.handler is None, "irq masked in handler")
check(br.poll() == 1 and seen == ["rx"], "poll dispatches rx")
check(irq.handler is not None, "irq re-armed by poll")
# pin still low -> flag set again for next poll
check(br.poll() == 1 and seen == ["rx", "rx"], "level re-dispatch")
irq.value(1)
br.poll()  # drain the re-set flag
seen.clear()
irq_fast.handler(irq_fast)
check(br.poll() == 1 and seen == ["event"], "poll dispatches event")

if errors == 0:
    print("PASS errors=0")
else:
    print("FAIL errors=%d" % errors)
    sys.exit(1)

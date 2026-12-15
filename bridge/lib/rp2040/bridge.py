# bridge.py -- Shrike-lite bridge library for RP2040 MicroPython
# Protocol v3 (see ../PROTOCOL.md): three channels over one SPI link --
# stream (direct byte handshake, burst frames), mailbox (fixed 4-byte
# low-latency round trip), register (2-byte cmd+addr/data frames, 3 bytes
# with sck_sync=True). last_tx_avail is 0/1 (TX holding occupancy), not a
# byte count.
#
# sck_sync=True is for an FPGA built with SCK_SYNC=1 (SCK-synchronous front
# end): register frames are 3 bytes (the API does not change) and the SCK
# limit is SCK_SYNC_MAX_BAUDRATE. The default (False) is the conventional
# behaviour. machine.SPI cannot choose where MISO is sampled (the C library's
# PIO backend can); that machine.SPI works against the SCK-synchronous FPGA
# at all is NOT verified on hardware.
#
# Buffers are preallocated; the IRQ handlers only set a flag and mask
# the interrupt. Call poll() from the main loop to dispatch callbacks.

try:
    from machine import Pin, SPI
except ImportError:  # CPython (mock tests inject spi/cs/pins)
    Pin = None
    SPI = None

CMD_STATUS = 0x00
CMD_XFER = 0x01
CMD_READ = 0x02
CMD_WRITE = 0x03
CMD_MBOX = 0x10

_MAX_PAYLOAD = 255
_FRAME = _MAX_PAYLOAD + 2

# Highest SCK with an SCK_SYNC=1 FPGA (measured with the C library's PIO
# backend: 255 bytes x 400 frames error free; 31.25 MHz failed). Checked only
# when sck_sync=True; the conventional 8 MHz limit is not enforced here.
SCK_SYNC_MAX_BAUDRATE = 25_000_000


def load_fpga(bin_path="FPGA_bitstream_MCU.bin"):
    """Load a bitstream (.bin) into the FPGA via the shrike helper
    module already on the device. Call before creating Bridge()."""
    import gc
    gc.collect()  # flash() allocates the whole .bin; avoid fragmentation
    import shrike
    shrike.reset()
    shrike.flash(bin_path)


class Bridge:
    def __init__(self, baudrate=4_000_000, spi_id=0,
                 sck=2, mosi=3, miso=0, cs=1, irq=15, irq_fast=14,
                 spi=None, cs_pin=None, irq_pin=None, irq_fast_pin=None,
                 sck_sync=False):
        if sck_sync and baudrate > SCK_SYNC_MAX_BAUDRATE:
            raise ValueError("baudrate above %d with sck_sync"
                             % SCK_SYNC_MAX_BAUDRATE)
        self._sck_sync = sck_sync
        if spi is None:
            if SPI is None:
                raise RuntimeError("machine module unavailable; "
                                   "inject spi/cs_pin for testing")
            spi = SPI(spi_id, baudrate=baudrate, polarity=0, phase=0,
                      bits=8, firstbit=SPI.MSB,
                      sck=Pin(sck), mosi=Pin(mosi), miso=Pin(miso))
            cs_pin = Pin(cs, Pin.OUT, value=1)
            irq_pin = Pin(irq, Pin.IN, Pin.PULL_UP)
            irq_fast_pin = Pin(irq_fast, Pin.IN, Pin.PULL_UP)
        self._spi = spi
        self._cs = cs_pin
        self._irq_pin = irq_pin
        self._irq_fast_pin = irq_fast_pin
        self._tx = bytearray(_FRAME)
        self._rx = bytearray(_FRAME)
        self._txv = memoryview(self._tx)
        self._rxv = memoryview(self._rx)
        self._on_rx = None
        self._on_event = None
        self._rx_flag = False
        self._event_flag = False
        self.last_status = 0
        self.last_tx_avail = 0

    # -- low level ----------------------------------------------------
    def _frame(self, cmd, payload, payload_len):
        """Run one frame. payload: bytes-like or None (dummy zeros).
        Returns memoryview of response payload (valid until next call)."""
        tx = self._tx
        tx[0] = cmd
        tx[1] = payload_len
        if payload is not None:
            tx[2:2 + payload_len] = payload
        else:
            for i in range(payload_len):
                tx[2 + i] = 0
        n = payload_len + 2
        self._cs.value(0)
        try:
            self._spi.write_readinto(self._txv[:n], self._rxv[:n])
        finally:
            self._cs.value(1)
        self.last_status = self._rx[0]
        self.last_tx_avail = self._rx[1]
        return self._rxv[2:n]

    # -- stream channel ----------------------------------------------
    def write(self, data):
        """Send bytes to the FPGA stream RX (chunked into frames).
        The FPGA user logic must accept each byte before the next
        arrives or bytes are dropped (STATUS bit4 overflow)."""
        mv = memoryview(data)
        off = 0
        while off < len(data):
            chunk = min(_MAX_PAYLOAD, len(data) - off)
            self._frame(CMD_WRITE, mv[off:off + chunk], chunk)
            off += chunk

    def read(self, n):
        """Read n bytes from the FPGA stream TX.
        Bytes the FPGA user logic does not supply in time come back
        as 0x00 (underrun, STATUS bit3 on the next frame)."""
        out = bytearray()
        while n > 0:
            chunk = min(_MAX_PAYLOAD, n)
            resp = self._frame(CMD_READ, None, chunk)
            out += resp
            n -= chunk
        return bytes(out)

    def xfer(self, data):
        """Full duplex: send data, return same-length response."""
        mv = memoryview(data)
        out = bytearray()
        off = 0
        while off < len(data):
            chunk = min(_MAX_PAYLOAD, len(data) - off)
            resp = self._frame(CMD_XFER, mv[off:off + chunk], chunk)
            out += resp
            off += chunk
        return bytes(out)

    def status(self):
        """Return (status_byte, tx_avail). Clears sticky overflow bits."""
        self._frame(CMD_STATUS, None, 0)
        return self.last_status, self.last_tx_avail

    # -- mailbox channel ---------------------------------------------
    def mbox(self, data4):
        """4-byte round trip. Returns the 4-byte response."""
        if len(data4) != 4:
            raise ValueError("mbox payload must be exactly 4 bytes")
        resp = self._frame(CMD_MBOX, data4, 4)
        return bytes(resp)

    # -- register channel (cmd+addr / data frames) --------------------
    # Conventional FPGA: 2 bytes, the value comes back in byte 2.
    # sck_sync: 3 bytes (cmd+addr, dummy whose response is STATUS, value);
    # the data goes in byte 3 and the value comes back in byte 3.
    def _reg_frame(self, cmd_addr, data):
        tx = self._tx
        tx[0] = cmd_addr
        if self._sck_sync:
            tx[1] = 0
            tx[2] = data
            n = 3
        else:
            tx[1] = data
            n = 2
        self._cs.value(0)
        try:
            self._spi.write_readinto(self._txv[:n], self._rxv[:n])
        finally:
            self._cs.value(1)
        self.last_status = self._rx[0]
        self.last_tx_avail = 0  # not meaningful for register frames
        return self._rx[n - 1]

    def reg_write(self, addr, data):
        """Write data to register addr (0-31). Returns old value."""
        if not 0 <= addr <= 31:
            raise ValueError("reg addr must be 0-31")
        return self._reg_frame(0x20 | addr, data & 0xFF)

    def reg_read(self, addr):
        """Read register addr (0-31)."""
        if not 0 <= addr <= 31:
            raise ValueError("reg addr must be 0-31")
        return self._reg_frame(0x40 | addr, 0)

    # -- interrupts ---------------------------------------------------
    def on_rx(self, callback):
        self._on_rx = callback
        self._arm(self._irq_pin, self._irq_rx_handler)

    def on_event(self, callback):
        self._on_event = callback
        self._arm(self._irq_fast_pin, self._irq_event_handler)

    def _arm(self, pin, handler):
        if pin is not None and Pin is not None:
            pin.irq(handler=handler, trigger=Pin.IRQ_FALLING)
        elif pin is not None:
            pin.irq(handler=handler, trigger=2)  # IRQ_FALLING value

    def _irq_rx_handler(self, pin):
        # Flag only; no SPI, no allocation. Mask until poll() re-arms.
        self._rx_flag = True
        pin.irq(handler=None)

    def _irq_event_handler(self, pin):
        self._event_flag = True
        pin.irq(handler=None)

    def poll(self):
        """Dispatch pending IRQ callbacks in main-loop context.
        Returns number of callbacks dispatched."""
        dispatched = 0
        if self._rx_flag:
            self._rx_flag = False
            try:
                if self._on_rx is not None:
                    self._on_rx(self)
                    dispatched += 1
            finally:
                self._arm(self._irq_pin, self._irq_rx_handler)
            if self._irq_pin is not None and self._irq_pin.value() == 0:
                self._rx_flag = True  # still asserted; handle next poll
        if self._event_flag:
            self._event_flag = False
            try:
                if self._on_event is not None:
                    self._on_event(self)
                    dispatched += 1
            finally:
                self._arm(self._irq_fast_pin, self._irq_event_handler)
            if (self._irq_fast_pin is not None
                    and self._irq_fast_pin.value() == 0):
                self._event_flag = True
        return dispatched


if __name__ == "__main__":
    # Standalone smoke check: load bitstream, read STATUS, one mbox.
    load_fpga()
    _b = Bridge()
    _st, _avail = _b.status()
    print("status=%02x avail=%d version=%d" % (_st, _avail, _st & 0x07))
    # Mailbox response is the value presented before the frame,
    # so the reply to a value comes back on the next mbox call.
    print("mbox prime ->", _b.mbox(b"\x12\x34\x56\x78").hex())
    print("mbox 12345678 ->", _b.mbox(b"\x00\x00\x00\x00").hex())

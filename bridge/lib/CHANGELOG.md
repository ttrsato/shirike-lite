# Changelog

## Protocol v3 / library 0.3.0 (2026-12-13)

- Register channel added (7seg style): fixed 2-byte frames,
  1st byte cmd+addr (0x20-0x3F write, 0x40-0x5F read, addr 0-31),
  2nd byte data; MISO 2nd byte returns register value (old on
  write). No register file in core; user logic holds storage via
  reg_addr/reg_wdata/reg_we/reg_rdata (reg_rdata must follow
  reg_addr combinationally).
- Channel selection parameters ENABLE_STREAM / ENABLE_MBOX /
  ENABLE_REG (default all 1). Disabled channels synthesize away;
  their commands are no-ops. STATUS always available.
  Resource (yosys, core only, compact spi_target): all
  117 LUT/158 FF, REG-only 52/73, STREAM-only 75/90,
  MBOX-only 70/123, none 41/51.
- bridge.py: reg_write() / reg_read() added.
- Synthesis must use -nolutram in addition to widemux off:
  -abc9 drops LUTRAM cells (2026-12-13 finding).
- Compact spi_target: MOSI sampled raw (no synchronizer),
  combinational rx_byte/miso/frame pulses; -12 FF.
- Verified on hardware 2026-12-13: SCK 6MHz OK 241.5 kB/s
  (8MHz NG), REG write/read OK, MBOX OK. Loopback CLB 71/140.

## Protocol v2 / library 0.2.0 (2026-12-12)

- FIFO-less minimal core (user decision: providing FIFOs does not
  suit this FPGA -- depth-8 FIFOs already took CLB 110/140, leaving
  no room for the application circuit). Stream channel is now a
  direct byte handshake with 1-byte holding registers; buffering is
  the application's responsibility. Burst frames retained.
- `bridge_core`: removed FIFO/BRAM ports and parameters
  (`FIFO_DEPTH`, `USE_BRAM_FIFO`). STATUS bit7 = TX holding full,
  bit6 = RX holding empty, bit5 reserved, version = 2.
  TX_AVAIL is now 0/1 (holding occupancy). TX byte is committed to
  MISO just after the previous byte completes, freeing the holding
  register for refill during clock-out. Echo loopback has 2-byte
  response delay.
- `sync_fifo.v` / `bram_fifo.v` (not tracked in this repository) are no
  longer used by the core. Deleted the BRAM testbench and BRAM
  simulation model (BRAM FIFO variant superseded).
- TB rewritten for the new semantics (overflow on stall, refill
  burst READ, echo XFER, underrun, mailbox, 255-byte WRITE);
  PASS at SCK 4MHz and 8MHz. Mock test PASS.
- Verified on hardware 2026-12-13 (loopback): CLB 57/140,
  SCK 6MHz OK (231.9 kB/s), 8MHz bit errors; 102kB echo errors=0;
  mailbox ~275.6 us/frame at 6MHz; on_rx/on_event IRQ callbacks OK.
  Synthesis must use enableHardMultiplexerResources=false
  (-widemux 5 corrupts the netlist); post-synthesis simulation is
  part of the build check.

## Unreleased (2026-12-12, superseded by v2 above)

- BRAM FIFO option: `fpga/bram_fifo.v` (not tracked in this repository; same FWFT interface as
  `sync_fifo`, storage in external BRAM hard macro, 3-entry skid +
  prefetch hides synchronous read latency) and
  `bridge_core` parameter `USE_BRAM_FIFO` (default 0; 1 exposes
  `bram0_*` = RX FIFO, `bram1_*` = TX FIFO). Motivation: 64-byte x2
  FIFOs in flip-flops overflowed the SLG47910 (CLB 402/140).
- Simulation: a behavioral BRAM model (assumptions UNVERIFIED
  against Renesas docs) and a BRAM testbench, both removed in v2.
  Both TBs PASS.
- Not yet verified: BRAM timing semantics, second BRAM
  availability/IO records, Go Configure synthesis/utilization,
  hardware.

## Protocol v1 / library 0.1.0 (2026-12-12)

- Initial skeleton per SPEC v0.2 (user-approved direction).
- Two logical channels over one SPI link: stream (RX/TX FIFOs,
  burst frames up to 255 bytes) and mailbox (fixed 4-byte register
  window, 1-frame round trip).
- FPGA: `bridge_core.v`, `sync_fifo.v` (FWFT; not tracked in this repository), `spi_target.v`
  (own implementation; Renesas Module Library copy was unavailable,
  interface kept small for swapping), self-checking TB
  (`fpga/sim/tb_bridge_core.v`, no VCD by default).
- RP2040: `bridge.py` MicroPython library (preallocated buffers,
  flag-only IRQ handlers, `poll()` dispatch) + CPython mock test.
- Verified in simulation at SCK 4MHz and 8MHz; not yet verified on
  hardware or in Go Configure synthesis.

`timescale 1ns / 1ps
// sck_sync/integ: bridge_core with SCK_SYNC=1 (SCK-synchronous front end) and
// the loopback user logic of bridge_loopback, with 32 real registers.
//   stream  : RX -> TX echo (response is 2 bytes late)
//   mailbox : response = value received in the previous MBOX frame; mbox_event on every frame
//   reg     : 2**REG_AW x 8 bit registers (REG_AW=5: all 32 addresses distinct)
// OSC 50 MHz (core) + SCK rising edge on Logic-As-Clock 0 (2 clock nets).
// The LaC loop (spi_sck -> ref_lac0_clk -> lac0_clk) was verified on hardware.
// The ENABLE_* / SCK_SYNC defaults are overwritten by build.sh for the
// resource comparison builds; leave them at 1 here.
// With SCK_SYNC=0 the LaC pins stay unused and spi_sck goes to the core
// directly (conventional front end; only used for the comparison builds).
(* top *) module top
  #(
   parameter ENABLE_STREAM = 1,
   parameter ENABLE_MBOX   = 1,
   parameter ENABLE_REG    = 1,
   parameter SCK_SYNC      = 1,
   parameter REG_AW        = 5,    // register address bits used (5 = all 32)
   parameter REG_DW        = 8     // register data bits stored (the rest read 0)
  )
  (
   (* iopad_external_pin, clkbuf_inhibit *) input clk,
   (* iopad_external_pin *) input        rst_n,
   (* iopad_external_pin *) output       clk_en,
   // SPI (RP2040 GP0-3)
   (* iopad_external_pin *) input        spi_ss_n,
   (* iopad_external_pin *) input        spi_sck,
   (* iopad_external_pin *) input        spi_mosi,
   (* iopad_external_pin *) output       spi_miso,
   (* iopad_external_pin *) output       spi_miso_en,
   // Logic-As-Clock 0 (SCK -> clock tree)
   (* iopad_external_pin *) output       ref_lac0_clk,
   (* iopad_external_pin *) output       lac0_en,
   (* iopad_external_pin, clkbuf_inhibit *) input lac0_clk,
   // IRQ (RP2040 GP15 / GP14)
   (* iopad_external_pin *) output       irq_n,
   (* iopad_external_pin *) output       irq_n_oe,
   (* iopad_external_pin *) output       irq_fast_n,
   (* iopad_external_pin *) output       irq_fast_n_oe
   );

  assign clk_en = 1'b1;
  assign ref_lac0_clk = spi_sck;
  assign lac0_en = 1'b1;
  assign irq_n_oe = 1'b1;
  assign irq_fast_n_oe = 1'b1;

  wire [7:0]  rx_data;
  wire        rx_valid;
  wire        tx_ready;
  wire [31:0] mbox_rx_data;
  wire        mbox_rx_valid;

  reg         mbox_event;

  // Register channel test storage: 32 real registers
  wire [4:0]  reg_addr;
  wire [7:0]  reg_wdata;
  wire        reg_we;
  reg  [REG_DW-1:0] regs [0:(1<<REG_AW)-1];
  wire [7:0]  reg_rdata = regs[reg_addr[REG_AW-1:0]];   // zero-extended
  integer ri;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (ri = 0; ri < (1<<REG_AW); ri = ri + 1) regs[ri] <= {REG_DW{1'b0}};
    end else if (reg_we) begin
      regs[reg_addr[REG_AW-1:0]] <= reg_wdata[REG_DW-1:0];
    end
  end

  // the response is the value received in the previous MBOX frame:
  // mbox_rx_data holds it until the next frame completes, so no extra storage
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) mbox_event <= 1'b0;
    else        mbox_event <= mbox_rx_valid;
  end

  bridge_core #(
    .ENABLE_STREAM(ENABLE_STREAM), .ENABLE_MBOX(ENABLE_MBOX),
    .ENABLE_REG(ENABLE_REG), .SCK_SYNC(SCK_SYNC)
  ) u_bridge (
    .clk          (clk),
    .rst_n        (rst_n),
    .spi_ss_n     (spi_ss_n),
    .spi_sck      (SCK_SYNC != 0 ? lac0_clk : spi_sck),
    .spi_mosi     (spi_mosi),
    .spi_miso     (spi_miso),
    .spi_miso_oe  (spi_miso_en),
    .irq_n        (irq_n),
    .irq_fast_n   (irq_fast_n),
    .rx_data      (rx_data),
    .rx_valid     (rx_valid),
    .rx_ready     (tx_ready),
    .tx_data      (rx_data),
    .tx_valid     (rx_valid),
    .tx_ready     (tx_ready),
    .mbox_rx_data (mbox_rx_data),
    .mbox_rx_valid(mbox_rx_valid),
    .mbox_tx_data (mbox_rx_data),
    .mbox_event   (mbox_event),
    .reg_addr     (reg_addr),
    .reg_wdata    (reg_wdata),
    .reg_we       (reg_we),
    .reg_rdata    (reg_rdata)
  );
endmodule

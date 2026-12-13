`timescale 1ns / 1ps
// bridge_loopback: bridge_core（FIFOなし最小コア、protocol v3）の検証用トップ。
// ストリームは RX -> TX 折り返し（エコー、応答は2byte遅延）、
// メールボックスは受信値 + 1 を応答として返す。受信のたびに
// mbox_event を立てて irq_fast_n の動作も確認できるようにする。
(* top *) module top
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
   // IRQ (RP2040 GP15 / GP14)
   (* iopad_external_pin *) output       irq_n,
   (* iopad_external_pin *) output       irq_n_oe,
   (* iopad_external_pin *) output       irq_fast_n,
   (* iopad_external_pin *) output       irq_fast_n_oe
   );

  assign clk_en = 1'b1;
  assign irq_n_oe = 1'b1;
  assign irq_fast_n_oe = 1'b1;

  wire [7:0]  rx_data;
  wire        rx_valid;
  wire        tx_ready;
  wire [31:0] mbox_rx_data;
  wire        mbox_rx_valid;

  reg  [31:0] mbox_resp;
  reg         mbox_event;

  // Register channel test storage: 8 registers (addr[2:0] only,
  // upper addr bits fold; test use only, not a general regfile)
  wire [4:0]  reg_addr;
  wire [7:0]  reg_wdata;
  wire        reg_we;
  reg  [7:0]  regs [0:7];
  wire [7:0]  reg_rdata = regs[reg_addr[2:0]];
  integer ri;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (ri = 0; ri < 8; ri = ri + 1) regs[ri] <= 8'h00;
    end else if (reg_we) begin
      regs[reg_addr[2:0]] <= reg_wdata;
    end
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mbox_resp  <= 32'h0;
      mbox_event <= 1'b0;
    end else begin
      mbox_event <= mbox_rx_valid;
      if (mbox_rx_valid)
        mbox_resp <= mbox_rx_data + 32'd1;
    end
  end

  bridge_core u_bridge (
    .clk          (clk),
    .rst_n        (rst_n),
    .spi_ss_n     (spi_ss_n),
    .spi_sck      (spi_sck),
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
    .mbox_tx_data (mbox_resp),
    .mbox_event   (mbox_event),
    .reg_addr     (reg_addr),
    .reg_wdata    (reg_wdata),
    .reg_we       (reg_we),
    .reg_rdata    (reg_rdata)
  );

endmodule

// bridge_core.v -- Shrike-lite bridge core (protocol v3, see ../PROTOCOL.md)
//
// Selects the SPI front end at generation time:
//   SCK_SYNC = 0 : conventional (bridge_core_std.v). Everything runs on the
//                  50MHz clk; SS/SCK/MOSI are synchronized and sampled there.
//                  spi_sck is a plain pad input. SCK up to 8MHz.
//   SCK_SYNC = 1 : SCK-synchronous (bridge_core_sck.v, spi_front_sck.v).
//                  The shift registers run on the rising edge of SCK, so
//                  spi_sck MUST be the Logic-As-Clock clock (lac0_clk, SCK
//                  pad -> ref_lac0_clk -> lac0_clk, see the sck_sync
//                  top module and SDC). SCK up to 25MHz.
// The unused side is not instantiated and disappears in synthesis.
//
// Ports and handshakes are identical in both modes; the one visible
// difference to the host is the REG frame (SCK_SYNC=1: 3 bytes, see
// PROTOCOL.md), plus the timing rules in PROTOCOL.md "SCK 同期版".
// ENABLE_STREAM / ENABLE_MBOX / ENABLE_REG work as in bridge_core_std.v.
`default_nettype none

module bridge_core #(
    parameter ENABLE_STREAM = 1,
    parameter ENABLE_MBOX   = 1,
    parameter ENABLE_REG    = 1,
    parameter SCK_SYNC      = 0
) (
    input  wire        clk,
    input  wire        rst_n,
    // SPI pins (spi_sck: lac0_clk when SCK_SYNC=1)
    input  wire        spi_ss_n,
    input  wire        spi_sck,
    input  wire        spi_mosi,
    output wire        spi_miso,
    output wire        spi_miso_oe,
    // Interrupts (active low, level)
    output wire        irq_n,
    output wire        irq_fast_n,
    // Stream user IF
    output wire [7:0]  rx_data,
    output wire        rx_valid,
    input  wire        rx_ready,
    input  wire [7:0]  tx_data,
    input  wire        tx_valid,
    output wire        tx_ready,
    // Mailbox user IF
    output wire [31:0] mbox_rx_data,
    output wire        mbox_rx_valid,
    input  wire [31:0] mbox_tx_data,
    input  wire        mbox_event,
    // Register user IF
    output wire [4:0]  reg_addr,
    output wire [7:0]  reg_wdata,
    output wire        reg_we,
    input  wire [7:0]  reg_rdata
);
    generate
        if (SCK_SYNC != 0) begin : g_sck
            bridge_core_sck #(
                .ENABLE_STREAM(ENABLE_STREAM), .ENABLE_MBOX(ENABLE_MBOX),
                .ENABLE_REG(ENABLE_REG)
            ) u_core (
                .clk(clk), .rst_n(rst_n),
                .spi_ss_n(spi_ss_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi),
                .spi_miso(spi_miso), .spi_miso_oe(spi_miso_oe),
                .irq_n(irq_n), .irq_fast_n(irq_fast_n),
                .rx_data(rx_data), .rx_valid(rx_valid), .rx_ready(rx_ready),
                .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready),
                .mbox_rx_data(mbox_rx_data), .mbox_rx_valid(mbox_rx_valid),
                .mbox_tx_data(mbox_tx_data), .mbox_event(mbox_event),
                .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_we(reg_we),
                .reg_rdata(reg_rdata)
            );
        end else begin : g_std
            bridge_core_std #(
                .ENABLE_STREAM(ENABLE_STREAM), .ENABLE_MBOX(ENABLE_MBOX),
                .ENABLE_REG(ENABLE_REG)
            ) u_core (
                .clk(clk), .rst_n(rst_n),
                .spi_ss_n(spi_ss_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi),
                .spi_miso(spi_miso), .spi_miso_oe(spi_miso_oe),
                .irq_n(irq_n), .irq_fast_n(irq_fast_n),
                .rx_data(rx_data), .rx_valid(rx_valid), .rx_ready(rx_ready),
                .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready),
                .mbox_rx_data(mbox_rx_data), .mbox_rx_valid(mbox_rx_valid),
                .mbox_tx_data(mbox_tx_data), .mbox_event(mbox_event),
                .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_we(reg_we),
                .reg_rdata(reg_rdata)
            );
        end
    endgenerate
endmodule

`default_nettype wire

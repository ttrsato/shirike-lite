// bridge_core_sck.v -- bridge core with the SCK-synchronous front end
// (SCK_SYNC=1 of bridge_core.v). Stream + MBOX + REG + STATUS.
//
// Same port names as bridge_core_std.v. `spi_sck` must be the Logic-As-Clock
// clock (lac0_clk). Protocol v3 frames, STATUS bits, stream and mailbox
// semantics, irq_n / irq_fast_n: as PROTOCOL.md. Differences visible to the
// host (see PROTOCOL.md "SCK 同期版"):
//   - REG frames are 3 bytes: cmd+addr, dummy (MISO = STATUS), value
//     (MISO = register value, old value on a write).
//   - MISO must be read just before the next SCK rising edge.
//   - CS low -> first SCK rising edge >= 100 ns, CS high time >= 200 ns.
//   - TX_AVAIL bit 0 = TX holding byte available when the 8th command bit
//     arrived (as before: command-reception time).
//   - Echo delay is still 2 bytes provided user logic keeps up.
//   - mbox_tx_data must be held for the whole frame (it is read by the SCK
//     domain at rises 16, 24, 32 and 40).
//   - reg_rdata must follow reg_addr combinationally: it is captured one clk
//     after the command byte reaches this domain (same as the conventional
//     core), and must stay valid until then only.
`default_nettype none

module bridge_core_sck #(
    parameter ENABLE_STREAM = 1,
    parameter ENABLE_MBOX   = 1,
    parameter ENABLE_REG    = 1
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        spi_ss_n,
    input  wire        spi_sck,       // lac0_clk
    input  wire        spi_mosi,
    output wire        spi_miso,
    output wire        spi_miso_oe,
    output wire        irq_n,
    output wire        irq_fast_n,
    output wire [7:0]  rx_data,
    output wire        rx_valid,
    input  wire        rx_ready,
    input  wire [7:0]  tx_data,
    input  wire        tx_valid,
    output wire        tx_ready,
    output reg  [31:0] mbox_rx_data,
    output reg         mbox_rx_valid,
    input  wire [31:0] mbox_tx_data,
    input  wire        mbox_event,
    output wire [4:0]  reg_addr,
    output reg  [7:0]  reg_wdata,
    output reg         reg_we,
    input  wire [7:0]  reg_rdata
);
    localparam CMD_STATUS = 8'h00;
    localparam CMD_XFER   = 8'h01;
    localparam CMD_READ   = 8'h02;
    localparam CMD_WRITE  = 8'h03;
    localparam CMD_MBOX   = 8'h10;

    // ---- stream holding registers ------------------------------------
    reg [7:0] rx_hold_data;
    reg       rx_hold_full;
    reg [7:0] tx_hold_data;
    reg       tx_fill_tgl;          // flips when a byte is written to tx_hold_data
    wire      take_s;               // flips (SCK domain) when it is shifted out
    wire      tx_hold_full = tx_fill_tgl ^ take_s;

    assign rx_data  = rx_hold_data;
    assign rx_valid = rx_hold_full;
    assign tx_ready = !tx_hold_full;
    assign irq_n    = !tx_hold_full;

    reg rx_ovf_sticky, underrun_prev, frame_underrun;
    wire [7:0] status_byte = {tx_hold_full, !rx_hold_full, 1'b0,
                              rx_ovf_sticky, underrun_prev, 3'd3};
    reg  [7:0] status_snap;         // frozen while CS is low

    // ---- mailbox event -----------------------------------------------
    reg mbox_event_prev, event_pending;
    assign irq_fast_n = !event_pending;
    reg [31:0] mbox_shift;

    // ---- register channel --------------------------------------------
    reg [4:0] reg_addr_r;
    reg       reg_cap;              // capture reg_rdata (1 clk after the command)
    reg [7:0] reg_snap;
    assign reg_addr = reg_addr_r;

    // ---- SPI front end -----------------------------------------------
    wire [7:0] spi_rx_byte;
    wire       spi_rx_valid, frame_start, frame_end, under_evt, ss_n_s;

    spi_front_sck #(
        .ENABLE_STREAM(ENABLE_STREAM), .ENABLE_MBOX(ENABLE_MBOX),
        .ENABLE_REG(ENABLE_REG)
    ) u_front (
        .clk(clk), .rst_n(rst_n),
        .sck(spi_sck), .ss_n(spi_ss_n), .mosi(spi_mosi),
        .miso(spi_miso), .miso_oe(spi_miso_oe),
        .status_snap(status_snap), .tx_data(tx_hold_data),
        .tx_fill_tgl(tx_fill_tgl),
        .reg_snap(reg_snap), .mbox_tx_data(mbox_tx_data),
        .tx_take_tgl_s(take_s),
        .rx_valid(spi_rx_valid), .rx_byte(spi_rx_byte),
        .underrun_evt(under_evt),
        .frame_start(frame_start), .frame_end(frame_end), .ss_n_s(ss_n_s)
    );

    // ---- frame state machine (clk domain, byte events from the front) --
    // byte_idx: 0=CMD, 1=LEN (REG: dummy), >=2 payload (REG: 2 = value)
    reg [8:0] byte_idx;
    reg [7:0] cmd;
    reg [7:0] len;
    wire [8:0] payload_idx = byte_idx - 9'd2;
    wire in_payload = (byte_idx >= 9'd2);
    wire cmd_is_stream_wr = ENABLE_STREAM && ((cmd == CMD_XFER) || (cmd == CMD_WRITE));
    wire cmd_is_reg_wr    = ENABLE_REG && (cmd[7:5] == 3'b001);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            byte_idx        <= 9'd0;
            cmd             <= CMD_STATUS;
            len             <= 8'd0;
            frame_underrun  <= 1'b0;
            rx_hold_data    <= 8'd0;
            rx_hold_full    <= 1'b0;
            tx_hold_data    <= 8'd0;
            tx_fill_tgl     <= 1'b0;
            rx_ovf_sticky   <= 1'b0;
            underrun_prev   <= 1'b0;
            status_snap     <= 8'd0;
            mbox_rx_data    <= 32'd0;
            mbox_rx_valid   <= 1'b0;
            mbox_shift      <= 32'd0;
            mbox_event_prev <= 1'b0;
            event_pending   <= 1'b0;
            reg_addr_r      <= 5'd0;
            reg_wdata       <= 8'd0;
            reg_we          <= 1'b0;
            reg_cap         <= 1'b0;
            reg_snap        <= 8'd0;
        end else begin
            mbox_rx_valid <= 1'b0;
            reg_we        <= 1'b0;
            reg_cap       <= 1'b0;

            if (ss_n_s) status_snap <= status_byte;

            if (ENABLE_STREAM && tx_valid && !tx_hold_full) begin
                tx_hold_data <= tx_data;
                tx_fill_tgl  <= ~tx_fill_tgl;
            end
            if (ENABLE_STREAM && rx_hold_full && rx_ready)
                rx_hold_full <= 1'b0;

            // Mailbox event latch (rising edge)
            mbox_event_prev <= mbox_event;
            if (ENABLE_MBOX && mbox_event && !mbox_event_prev)
                event_pending <= 1'b1;

            // register value for the address of this frame (one clk after
            // reg_addr_r changed); read by the SCK domain at rise 16
            if (ENABLE_REG && reg_cap)
                reg_snap <= reg_rdata;

            if (frame_start) begin
                byte_idx       <= 9'd0;
                frame_underrun <= 1'b0;
            end else if (frame_end) begin
                underrun_prev <= frame_underrun;
                byte_idx      <= 9'd0;
            end else if (spi_rx_valid) begin
                if (byte_idx != 9'd511)
                    byte_idx <= byte_idx + 1'b1;
                if (byte_idx == 9'd0) begin
                    cmd <= spi_rx_byte;
                    if (ENABLE_REG) begin
                        reg_addr_r <= spi_rx_byte[4:0];
                        reg_cap    <= 1'b1;
                    end
                    if (spi_rx_byte == CMD_STATUS)
                        rx_ovf_sticky <= 1'b0;
                end else if (byte_idx == 9'd1) begin
                    len <= spi_rx_byte;
                end else if (in_payload) begin
                    if (cmd_is_reg_wr && byte_idx == 9'd2) begin
                        reg_wdata <= spi_rx_byte;
                        reg_we    <= 1'b1;
                    end else if (cmd_is_stream_wr
                                 && payload_idx < {1'b0, len}) begin
                        if (!rx_hold_full || rx_ready) begin
                            rx_hold_data <= spi_rx_byte;
                            rx_hold_full <= 1'b1;
                        end else begin
                            rx_ovf_sticky <= 1'b1;
                        end
                    end else if (ENABLE_MBOX && cmd == CMD_MBOX && len == 8'd4) begin
                        if (payload_idx < 9'd4) begin
                            mbox_shift <= {mbox_shift[23:0], spi_rx_byte};
                            if (payload_idx == 9'd3) begin
                                mbox_rx_data  <= {mbox_shift[23:0], spi_rx_byte};
                                mbox_rx_valid <= 1'b1;
                                if (!(mbox_event && !mbox_event_prev))
                                    event_pending <= 1'b0;
                            end
                        end
                    end
                end
            end
            if (under_evt) frame_underrun <= 1'b1;
        end
    end
endmodule

`default_nettype wire

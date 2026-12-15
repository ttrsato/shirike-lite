// bridge_core_std.v -- conventional bridge core (SCK_SYNC=0): 50MHz sampling
// of SCK (protocol v3, see ../PROTOCOL.md). Instantiated by bridge_core.v.
//
// Channels are selectable at instantiation to save resources:
//   ENABLE_STREAM / ENABLE_MBOX / ENABLE_REG (default all 1).
// Disabled channel logic is constant-folded away by synthesis;
// its commands are ignored and its outputs are tied inactive.
// STATUS stays available in every configuration.
//
// FIFO-less minimal core (providing FIFOs
// does not suit the SLG47910V -- even depth-8 FIFOs took CLB 110/140,
// leaving no room for the application circuit).
//
// Three logical channels over one SPI link:
//   stream  : direct byte handshake, 1-byte holding register each way.
//             No buffering in the core; buffering is the application's
//             job (share BRAM with app data if needed). Burst frames
//             still work if user logic keeps up byte by byte -- at
//             SCK 8MHz a byte interval is ~1us = ~50 clk cycles.
//   mailbox : fixed 4-byte register window (low-latency round trip).
//   reg     : 2-byte frames, 1st byte = cmd+addr, 2nd = data
//             (the original 7seg style). 0x20-0x3F = write addr[4:0],
//             0x40-0x5F = read addr[4:0]. MISO byte2 returns the
//             register value presented by user logic (old value on
//             write). No register file inside the core; user logic
//             owns storage (reg_addr/reg_wdata/reg_we/reg_rdata).
//
// Stream semantics:
//   RX: payload byte lands in the holding register, rx_valid until
//       accepted (rx_valid && rx_ready at a clk edge). If the next
//       payload byte arrives while full and not accepted that cycle,
//       it is dropped and the sticky RX-overflow STATUS bit is set.
//   TX: tx_ready is high while the holding register is empty; a byte
//       is captured on tx_valid && tx_ready. During READ/XFER the
//       holding byte is committed to MISO just after the previous
//       byte completes, which frees the register so user logic can
//       refill it while that byte is being clocked out. If the
//       register is empty at commit time, 0x00 is sent and the
//       underrun flag is set. A byte committed to MISO is consumed
//       even if the frame is then aborted (CS rise).
//   irq_n is low while the TX holding register is full. Note it
//   toggles during an active burst frame as bytes are committed and
//   refilled; treat it as "data waiting" only outside frames.
//
// Single 50MHz synchronous design; SPI inputs are synchronized inside
// spi_target. Pin wiring lives in the application top module.
`default_nettype none

module bridge_core_std #(
    parameter ENABLE_STREAM = 1,
    parameter ENABLE_MBOX   = 1,
    parameter ENABLE_REG    = 1
) (
    input  wire        clk,
    input  wire        rst_n,
    // SPI pins
    input  wire        spi_ss_n,
    input  wire        spi_sck,
    input  wire        spi_mosi,
    output wire        spi_miso,
    output wire        spi_miso_oe,
    // Interrupts (active low, level)
    output wire        irq_n,       // TX holding register full
    output wire        irq_fast_n,  // mailbox event pending
    // Stream user IF: RX = RP2040 -> user, TX = user -> RP2040
    output wire [7:0]  rx_data,
    output wire        rx_valid,
    input  wire        rx_ready,
    input  wire [7:0]  tx_data,
    input  wire        tx_valid,
    output wire        tx_ready,
    // Mailbox user IF
    output reg  [31:0] mbox_rx_data,
    output reg         mbox_rx_valid, // 1-cycle pulse on MBOX frame done
    input  wire [31:0] mbox_tx_data,  // response, presented by user logic
    input  wire        mbox_event,    // rising edge asserts irq_fast_n
    // Register user IF (2-byte cmd+addr/data frames)
    output wire [4:0]  reg_addr,      // latched address of current frame
    output reg  [7:0]  reg_wdata,
    output reg         reg_we,        // 1-cycle pulse on REG write done
    input  wire [7:0]  reg_rdata      // value for reg_addr, user-presented
);
    localparam CMD_STATUS = 8'h00;
    localparam CMD_XFER   = 8'h01;
    localparam CMD_READ   = 8'h02;
    localparam CMD_WRITE  = 8'h03;
    localparam CMD_MBOX   = 8'h10;
    // REG frames: cmd byte 0x20-0x3F write / 0x40-0x5F read, addr=cmd[4:0]
    wire cmd_is_reg_wr = ENABLE_REG && (cmd[7:5] == 3'b001);
    wire cmd_is_reg_rd = ENABLE_REG && (cmd[7:5] == 3'b010);
    wire cmd_is_reg    = cmd_is_reg_wr || cmd_is_reg_rd;

    // ---- Stream holding registers -----------------------------------
    reg [7:0] rx_hold_data;
    reg       rx_hold_full;
    reg [7:0] tx_hold_data;
    reg       tx_hold_full;

    assign rx_data  = rx_hold_data;
    assign rx_valid = rx_hold_full;
    assign tx_ready = !tx_hold_full;
    assign irq_n    = !tx_hold_full;

    // ---- Status ------------------------------------------------------
    reg rx_ovf_sticky, underrun_prev;
    wire [7:0] status_byte = {tx_hold_full, !rx_hold_full,
                              1'b0, rx_ovf_sticky,
                              underrun_prev, 3'd3};
    wire [7:0] tx_avail_byte = tx_hold_full ? 8'd1 : 8'd0;

    // ---- Mailbox event ----------------------------------------------
    reg mbox_event_prev, event_pending;
    assign irq_fast_n = !event_pending;

    // ---- SPI target --------------------------------------------------
    reg  [7:0] spi_tx_byte;
    wire [7:0] spi_rx_byte;
    wire       spi_rx_valid, frame_start, frame_end;

    spi_target u_spi (
        .clk(clk), .rst_n(rst_n),
        .i_ss_n(spi_ss_n), .i_sck(spi_sck), .i_mosi(spi_mosi),
        .o_miso(spi_miso), .o_miso_oe(spi_miso_oe),
        .i_tx_byte(spi_tx_byte),
        .o_rx_byte(spi_rx_byte), .o_rx_valid(spi_rx_valid),
        .o_frame_start(frame_start), .o_frame_end(frame_end)
    );

    // ---- Frame state machine ----------------------------------------
    // byte_idx: 0=CMD, 1=LEN, >=2 payload (payload_idx = byte_idx-2)
    reg [8:0] byte_idx;
    reg [7:0] cmd;
    reg [7:0] len;
    reg       frame_underrun;
    reg       prep_pending;   // prepare spi_tx_byte next cycle
    reg [8:0] prep_idx;
    reg [31:0] mbox_shift;
    reg [4:0]  reg_addr_r;
    assign reg_addr = reg_addr_r;

    wire [8:0] payload_idx = byte_idx - 9'd2;
    wire in_payload = (byte_idx >= 9'd2);
    wire cmd_is_stream_rd = ENABLE_STREAM && ((cmd == CMD_XFER) || (cmd == CMD_READ));
    wire cmd_is_stream_wr = ENABLE_STREAM && ((cmd == CMD_XFER) || (cmd == CMD_WRITE));
    // Is the byte being prepared a stream-read payload byte?
    wire prep_is_tx = (prep_idx >= 9'd2)
                      && ((prep_idx - 9'd2) < {1'b0, len})
                      && cmd_is_stream_rd;

    // Response byte for a given frame byte index, from current state.
    // Evaluated one cycle after the previous byte completed.
    function [7:0] resp_byte;
        input [8:0] idx;
        begin
            if (idx == 9'd0)
                resp_byte = status_byte;
            else if (idx == 9'd1)
                resp_byte = cmd_is_reg ? reg_rdata : tx_avail_byte;
            else if (ENABLE_MBOX && cmd == CMD_MBOX) begin
                case (idx - 9'd2)
                    9'd0:    resp_byte = mbox_tx_data[31:24];
                    9'd1:    resp_byte = mbox_tx_data[23:16];
                    9'd2:    resp_byte = mbox_tx_data[15:8];
                    9'd3:    resp_byte = mbox_tx_data[7:0];
                    default: resp_byte = 8'h00;
                endcase
            end else if (cmd_is_stream_rd)
                resp_byte = tx_hold_full ? tx_hold_data : 8'h00;
            else
                resp_byte = 8'h00;
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            byte_idx        <= 9'd0;
            cmd             <= CMD_STATUS;
            len             <= 8'd0;
            frame_underrun  <= 1'b0;
            prep_pending    <= 1'b0;
            prep_idx        <= 9'd0;
            spi_tx_byte     <= 8'd0;
            rx_hold_data    <= 8'd0;
            rx_hold_full    <= 1'b0;
            tx_hold_data    <= 8'd0;
            tx_hold_full    <= 1'b0;
            rx_ovf_sticky   <= 1'b0;
            underrun_prev   <= 1'b0;
            mbox_rx_data    <= 32'd0;
            mbox_rx_valid   <= 1'b0;
            mbox_shift      <= 32'd0;
            mbox_event_prev <= 1'b0;
            event_pending   <= 1'b0;
            reg_addr_r      <= 5'd0;
            reg_wdata       <= 8'd0;
            reg_we          <= 1'b0;
        end else begin
            mbox_rx_valid <= 1'b0;
            reg_we        <= 1'b0;

            // TX capture: user byte into empty holding register.
            // (Later assignments below may override tx_hold_full:
            // commit-at-prep frees it; capture only fires when empty,
            // so the two never conflict in the same cycle.)
            if (ENABLE_STREAM && tx_valid && !tx_hold_full) begin
                tx_hold_data <= tx_data;
                tx_hold_full <= 1'b1;
            end

            // RX accept: user takes the held byte.
            // (Payload arrival below may refill in the same cycle.)
            if (ENABLE_STREAM && rx_hold_full && rx_ready)
                rx_hold_full <= 1'b0;

            // Mailbox event latch (rising edge)
            mbox_event_prev <= mbox_event;
            if (ENABLE_MBOX && mbox_event && !mbox_event_prev)
                event_pending <= 1'b1;

            // Prepare next MISO byte (delayed 1 cycle, see resp_byte).
            // Committing a TX byte here frees the holding register
            // for refill while the byte is clocked out.
            if (prep_pending) begin
                spi_tx_byte <= resp_byte(prep_idx);
                if (prep_is_tx) begin
                    if (tx_hold_full)
                        tx_hold_full <= 1'b0;
                    else
                        frame_underrun <= 1'b1;
                end
                prep_pending <= 1'b0;
            end else if (byte_idx == 9'd0) begin
                // Keep STATUS presented so it is current at CS fall
                spi_tx_byte <= status_byte;
            end

            if (frame_start) begin
                byte_idx       <= 9'd0;
                frame_underrun <= 1'b0;
                spi_tx_byte    <= status_byte;
                prep_pending   <= 1'b0;
            end else if (frame_end) begin
                prep_pending  <= 1'b0;
                underrun_prev <= frame_underrun;
                byte_idx      <= 9'd0;
                spi_tx_byte   <= status_byte;
            end else if (spi_rx_valid) begin
                if (byte_idx != 9'd511)
                    byte_idx <= byte_idx + 1'b1;
                prep_pending <= 1'b1;
                prep_idx     <= byte_idx + 1'b1;

                if (byte_idx == 9'd0) begin
                    cmd <= spi_rx_byte;
                    if (ENABLE_REG)
                        reg_addr_r <= spi_rx_byte[4:0];
                    if (spi_rx_byte == CMD_STATUS)
                        rx_ovf_sticky <= 1'b0;
                end else if (byte_idx == 9'd1) begin
                    len <= spi_rx_byte;
                    if (cmd_is_reg_wr) begin
                        reg_wdata <= spi_rx_byte;
                        reg_we    <= 1'b1;
                    end
                end else if (in_payload) begin
                    if (cmd_is_stream_wr
                            && payload_idx < {1'b0, len}) begin
                        if (!rx_hold_full || rx_ready) begin
                            rx_hold_data <= spi_rx_byte;
                            rx_hold_full <= 1'b1;
                        end else begin
                            rx_ovf_sticky <= 1'b1; // byte dropped
                        end
                    end else if (ENABLE_MBOX && cmd == CMD_MBOX && len == 8'd4) begin
                        if (payload_idx < 9'd4) begin
                            mbox_shift <= {mbox_shift[23:0], spi_rx_byte};
                            if (payload_idx == 9'd3) begin
                                mbox_rx_data  <= {mbox_shift[23:0],
                                                  spi_rx_byte};
                                mbox_rx_valid <= 1'b1;
                                if (!(mbox_event && !mbox_event_prev))
                                    event_pending <= 1'b0;
                            end
                        end
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire

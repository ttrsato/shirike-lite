// spi_front_sck.v -- SCK-synchronous SPI front end (SCK_SYNC=1)
//
// Mode 0, MSB first. The shift registers, the bit counter and the byte
// boundary logic run on the rising edge of `sck` (SCK through Logic-As-Clock
// 0, lac0_clk). The rest of the bridge stays in the 50 MHz `clk` domain; bytes
// cross the domains with toggle synchronizers. `sck` is the ONLY clock edge
// used in the SCK domain (no negedge: a third clock net fails place&route).
//
// SCK may stop between frames and mid-frame. CS high is an asynchronous reset
// of the frame state in the SCK domain (a partial byte is dropped). The
// toggles are reset only by rst_n, so CS never fakes a byte event.
//
// MISO (one SCK period budget): the FPGA shifts MISO on the SCK rising edge;
// the master must read MISO just BEFORE the next rising edge (end of the Low
// phase), i.e. the bit shown after rise n is bit n of the response.
//   - Before rise 1 the first bit comes from `status_snap[7]` through a mux
//     (`first`), because there is no clock edge yet.
//   - Response byte 1 is chosen at rise 8 from the already registered command
//     bits (sh_in[6:4], no raw MOSI): REG frames get STATUS (status_snap), all
//     others TX_AVAIL (0, bit 0 = "TX holding byte available").
//   - Response bytes >= 2, chosen at the boundary from flags set while the
//     LEN byte arrives (kind: stream read / mailbox / register):
//       stream READ/XFER : the SCK domain takes the TX holding byte (tx_data),
//                          flipping take_tgl; the core sees "consumed".
//       MBOX             : mbox_tx_data bytes 3..0 (read directly; the user
//                          holds the value for the whole frame).
//       REG              : response byte 2 = reg_snap (the value for the
//                          address of this frame, captured by the core).
//
// CDC summary (all quasi-static buses are only read while stable):
//   rx_tgl / rx_lat    SCK -> clk  toggle + 8-bit hold (stable for 8 SCK periods)
//   take_tgl           SCK -> clk  "TX holding byte was shifted out"
//   under_tgl          SCK -> clk  "a TX byte was due but the register was empty"
//   tx_fill_tgl        clk -> SCK  "a new TX holding byte was written"
//                      (available = fill_s ^ take_tgl, no shared flag)
//   status_snap        clk -> SCK  frozen in clk domain while CS is low
//   tx_data            clk -> SCK  stable while available
//   reg_snap           clk -> SCK  written once per REG frame, ~2 clk after the
//                      command byte, read 8 SCK periods later (rise 16)
//   mbox_tx_data       user -> SCK held by the user during a frame
// frame_end is delayed by 3 clk so that the last byte's event always
// reaches the core first.
`default_nettype none

module spi_front_sck #(
    parameter ENABLE_STREAM = 1,
    parameter ENABLE_MBOX   = 1,
    parameter ENABLE_REG    = 1
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        sck,          // lac0_clk
    input  wire        ss_n,         // raw pad
    input  wire        mosi,         // raw pad
    output wire        miso,
    output wire        miso_oe,
    // core -> front
    input  wire [7:0]  status_snap,
    input  wire [7:0]  tx_data,
    input  wire        tx_fill_tgl,
    input  wire [7:0]  reg_snap,
    input  wire [31:0] mbox_tx_data,
    // front -> core (clk domain)
    output wire        tx_take_tgl_s,
    output wire        rx_valid,
    output wire [7:0]  rx_byte,
    output wire        underrun_evt,
    output wire        frame_start,
    output wire        frame_end,
    output wire        ss_n_s
);
    // ---------------- SCK domain ----------------
    wire rst_sck = ~rst_n | ss_n;   // async: frame state held while CS high

    reg [2:0] bit_cnt;
    reg       first;                // no rise yet in this frame
    reg [2:0] idx;                  // bytes completed (0 cmd, 1 len, ...), saturates at 7
    reg       srd;                  // cmd is XFER / READ
    reg       smb;                  // cmd is MBOX
    reg       sreg;                 // cmd is REG_WRITE / REG_READ
    reg [7:0] rem;                  // payload response bytes still due after the current
    reg [7:0] sh_out;
    reg [7:0] sh_in;
    reg [7:0] rx_lat;
    reg [1:0] fill_s;
    reg       rx_tgl, take_tgl, under_tgl;

    wire [7:0] cur   = {sh_in[6:0], mosi};
    wire       last  = (bit_cnt == 3'd7);
    wire       avail = fill_s[1] ^ take_tgl;
    // CMD of the byte being received is REG_WRITE (001) / REG_READ (010):
    // only the already registered upper bits are looked at (valid at rise 8)
    wire       cmd_reg_now = ENABLE_REG
                             && ((sh_in[6:4] == 3'b001) || (sh_in[6:4] == 3'b010));
    // a TX payload byte is due at this boundary
    wire       go    = ENABLE_STREAM && srd
                       && ((idx == 3'd1) ? (cur != 8'd0) : (rem != 8'd0));

    reg [7:0] mbox_byte;
    always @(*) begin
        case (idx)
            3'd1:    mbox_byte = mbox_tx_data[31:24];
            3'd2:    mbox_byte = mbox_tx_data[23:16];
            3'd3:    mbox_byte = mbox_tx_data[15:8];
            3'd4:    mbox_byte = mbox_tx_data[7:0];
            default: mbox_byte = 8'h00;
        endcase
    end

    assign miso    = first ? status_snap[7] : sh_out[7];
    assign miso_oe = ~ss_n;

    always @(posedge sck or posedge rst_sck) begin
        if (rst_sck) begin
            bit_cnt <= 3'd0;
            first   <= 1'b1;
            idx     <= 3'd0;
            srd     <= 1'b0;
            smb     <= 1'b0;
            sreg    <= 1'b0;
            rem     <= 8'd0;
            sh_out  <= 8'd0;
        end else begin
            first   <= 1'b0;
            bit_cnt <= bit_cnt + 3'd1;
            sh_out  <= first ? {status_snap[6:0], 1'b0} : {sh_out[6:0], 1'b0};
            // kind of the frame, from the CMD byte held in rx_lat while LEN arrives
            if (bit_cnt == 3'd1 && idx == 3'd1) begin
                srd  <= ENABLE_STREAM && ((rx_lat == 8'h01) || (rx_lat == 8'h02));
                smb  <= ENABLE_MBOX   && (rx_lat == 8'h10);
                sreg <= ENABLE_REG    && ((rx_lat[7:5] == 3'b001) || (rx_lat[7:5] == 3'b010));
            end
            if (bit_cnt == 3'd1 && idx == 3'd2)
                rem <= (rx_lat == 8'd0) ? 8'd0 : rx_lat - 8'd1;
            if (last) begin
                if (idx != 3'd7) idx <= idx + 3'd1;
                if (idx == 3'd0)
                    sh_out <= cmd_reg_now ? status_snap : {7'd0, avail};
                else if (sreg)
                    sh_out <= (idx == 3'd1) ? reg_snap : 8'h00;
                else if (smb)
                    sh_out <= mbox_byte;
                else
                    sh_out <= (go && avail) ? tx_data : 8'h00;
                if (idx >= 3'd2 && go)
                    rem <= rem - 8'd1;
            end
        end
    end

    // received byte hold (no reset needed: first used after a full byte)
    always @(posedge sck) begin
        sh_in <= cur;
        if (last) rx_lat <= cur;
    end

    // toggles and the fill synchronizer: reset by rst_n only
    always @(posedge sck or negedge rst_n) begin
        if (!rst_n) begin
            fill_s    <= 2'b00;
            rx_tgl    <= 1'b0;
            take_tgl  <= 1'b0;
            under_tgl <= 1'b0;
        end else begin
            fill_s <= {fill_s[0], tx_fill_tgl};
            if (last) begin
                rx_tgl <= ~rx_tgl;
                if (go) begin
                    if (avail) take_tgl  <= ~take_tgl;
                    else       under_tgl <= ~under_tgl;
                end
            end
        end
    end

    // ---------------- clk domain ----------------
    reg [1:0] ss_sync, rx_s, take_s, und_s;
    reg       ss_prev, rx_p, und_p;
    reg [2:0] fe_pipe;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ss_sync <= 2'b11; ss_prev <= 1'b1; fe_pipe <= 3'b000;
            rx_s <= 2'b00; rx_p <= 1'b0;
            take_s <= 2'b00;
            und_s <= 2'b00; und_p <= 1'b0;
        end else begin
            ss_sync <= {ss_sync[0], ss_n};
            ss_prev <= ss_sync[1];
            fe_pipe <= {fe_pipe[1:0], (!ss_prev && ss_sync[1])};
            rx_s    <= {rx_s[0], rx_tgl};
            rx_p    <= rx_s[1];
            take_s  <= {take_s[0], take_tgl};
            und_s   <= {und_s[0], under_tgl};
            und_p   <= und_s[1];
        end
    end
    assign ss_n_s        = ss_sync[1];
    assign frame_start   = ss_prev && !ss_sync[1];
    assign frame_end     = fe_pipe[2];
    assign rx_valid      = rx_s[1] ^ rx_p;
    assign rx_byte       = rx_lat;
    assign underrun_evt  = und_s[1] ^ und_p;
    assign tx_take_tgl_s = take_s[1];
endmodule

`default_nettype wire

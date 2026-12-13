// spi_target.v -- byte-wise SPI target (Mode 0, MSB first), compact
//
// SS/SCK are synchronized into the clk domain (2-flop) and edges
// are detected there; SCK is never used as a clock. MOSI goes
// through a 1-flop capture register: at SCK edge detection
// (40-60ns after the real edge) the captured value is the MOSI
// level from up to 20ns earlier, which keeps hold margin at
// SCK 6MHz (half period 83ns) instead of sampling raw MOSI
// just before the master changes it on the falling edge.
// The master must allow a few clk cycles between CS fall and the
// first SCK edge, and between bytes the core has until the next
// SCK falling edge to present i_tx_byte for the following byte.
//
//   o_rx_valid : 1-cycle pulse when a byte has been received
//   o_rx_byte  : received byte (valid with o_rx_valid)
//   i_tx_byte  : byte to transmit next; sampled at each byte boundary
//                (CS fall for the first byte, SCK falling edge after
//                a completed byte for subsequent bytes)
//   o_frame_start / o_frame_end : pulses on CS fall / rise
`default_nettype none

module spi_target (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       i_ss_n,
    input  wire       i_sck,
    input  wire       i_mosi,
    output wire       o_miso,
    output wire       o_miso_oe,
    input  wire [7:0] i_tx_byte,
    output wire [7:0] o_rx_byte,
    output reg        o_rx_valid,
    output wire       o_frame_start,
    output wire       o_frame_end
);
    // Synchronizers (SS/SCK 2-flop; MOSI 1-flop capture, see header)
    reg [1:0] ss_sync, sck_sync;
    reg ss_prev, sck_prev, mosi_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ss_sync  <= 2'b11;
            sck_sync <= 2'b00;
            ss_prev  <= 1'b1;
            sck_prev <= 1'b0;
            mosi_q   <= 1'b0;
        end else begin
            ss_sync  <= {ss_sync[0],  i_ss_n};
            sck_sync <= {sck_sync[0], i_sck};
            ss_prev  <= ss_sync[1];
            sck_prev <= sck_sync[1];
            mosi_q   <= i_mosi;
        end
    end
    wire ss_n_s  = ss_sync[1];
    wire sck_s   = sck_sync[1];
    wire ss_fall  =  ss_prev && !ss_n_s;
    wire ss_rise  = !ss_prev &&  ss_n_s;
    wire sck_rise = !sck_prev &&  sck_s && !ss_n_s;
    wire sck_fall =  sck_prev && !sck_s && !ss_n_s;
    // TX shift uses 1-stage fall detection (20-40ns after the real
    // falling edge instead of 40-60ns): MISO must be stable before
    // the master samples it on the next rising edge, which at
    // SCK 8MHz is only 62.5ns after the fall. RX sampling keeps
    // the 2-stage detection above.
    wire sck_fall_early = sck_sync[1] && !sck_sync[0] && !ss_n_s;

    assign o_miso_oe     = !ss_n_s;
    assign o_frame_start = ss_fall;
    assign o_frame_end   = ss_rise;

    reg [2:0] bit_cnt;
    reg [7:0] shift_in;
    reg [7:0] shift_out;
    assign o_rx_byte = shift_in;
    assign o_miso    = shift_out[7];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bit_cnt   <= 3'd0;
            shift_in  <= 8'd0;
            shift_out <= 8'd0;
            o_rx_valid <= 1'b0;
        end else begin
            o_rx_valid <= 1'b0;
            if (ss_fall) begin
                bit_cnt   <= 3'd0;
                shift_out <= i_tx_byte;
            end else if (ss_rise) begin
                bit_cnt <= 3'd0;
            end else begin
                if (sck_rise) begin
                    shift_in <= {shift_in[6:0], mosi_q};
                    bit_cnt  <= bit_cnt + 1'b1;
                    if (bit_cnt == 3'd7)
                        o_rx_valid <= 1'b1;
                end
                // Intra-byte shift early (MISO timing, see above);
                // byte-boundary load on the normal fall detection,
                // because the core needs that extra cycle to present
                // the next byte (early load broke 8MHz in tb_top).
                if (sck_fall_early && bit_cnt != 3'd0)
                    shift_out <= {shift_out[6:0], 1'b0};
                else if (sck_fall && bit_cnt == 3'd0)
                    shift_out <= i_tx_byte;
            end
        end
    end
endmodule

`default_nettype wire

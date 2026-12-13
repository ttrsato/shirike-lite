// tb_bridge_core.v -- self-checking TB for bridge_core (protocol v3,
// FIFO-less minimal core: 1-byte holding registers, direct handshake)
// No VCD by default; compile with -DDUMP to enable a scoped dump.
// Prints only PASS/FAIL + error count; $fatal on failure.
// SCK override: iverilog -Ptb_bridge_core.SCK_HALF_NS=62 (approx 8MHz)
`timescale 1ns/1ps
`default_nettype none

module tb_bridge_core;
    parameter SCK_HALF_NS = 125; // 4MHz SCK, 50MHz clk

    reg clk = 0, rst_n = 0;
    always #10 clk = ~clk;

    reg  spi_ss_n = 1, spi_sck = 0, spi_mosi = 0;
    wire spi_miso, spi_miso_oe, irq_n, irq_fast_n;
    wire [7:0] rx_data;
    wire rx_valid;
    wire tx_ready;
    wire [31:0] mbox_rx_data;
    wire mbox_rx_valid;
    reg  [31:0] mbox_tx_data = 32'hDEAD_BEEF;
    reg  mbox_event = 0;
    wire [4:0] reg_addr;
    wire [7:0] reg_wdata;
    wire reg_we;
    reg  [7:0] regs [0:31];
    wire [7:0] reg_rdata = regs[reg_addr];
    integer ri;
    initial for (ri = 0; ri < 32; ri = ri + 1) regs[ri] = 8'h00;
    always @(posedge clk) if (reg_we) regs[reg_addr] <= reg_wdata;

    // User-side model mux: manual / auto TX source / echo loopback
    reg        rx_ready_r = 0;
    reg        echo_en = 0;
    reg        src_en = 0;
    reg  [7:0] src [0:1023];
    integer    src_n = 0, src_idx = 0;
    wire       src_valid = src_en && (src_idx < src_n);
    wire [7:0] tx_data  = echo_en ? rx_data  : src[src_idx];
    wire       tx_valid = echo_en ? rx_valid : src_valid;
    wire       rx_ready = echo_en ? tx_ready : rx_ready_r;

    bridge_core dut (
        .clk(clk), .rst_n(rst_n),
        .spi_ss_n(spi_ss_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi),
        .spi_miso(spi_miso), .spi_miso_oe(spi_miso_oe),
        .irq_n(irq_n), .irq_fast_n(irq_fast_n),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_ready(rx_ready),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready),
        .mbox_rx_data(mbox_rx_data), .mbox_rx_valid(mbox_rx_valid),
        .mbox_tx_data(mbox_tx_data), .mbox_event(mbox_event),
        .reg_addr(reg_addr), .reg_wdata(reg_wdata),
        .reg_we(reg_we), .reg_rdata(reg_rdata)
    );

    integer errors = 0;
    task check;
        input condition;
        input [8*48-1:0] name;
        begin
            if (!condition) begin
                errors = errors + 1;
                $display("FAIL: %0s", name);
            end
        end
    endtask

    // User-side RX capture + TX source advance
    reg [7:0] cap [0:1023];
    integer cap_n = 0;
    always @(posedge clk) begin
        if (rx_valid && rx_ready) begin
            cap[cap_n] = rx_data;
            cap_n = cap_n + 1;
        end
        if (!echo_en && tx_valid && tx_ready)
            src_idx = src_idx + 1;
    end
    reg [31:0] mbox_cap = 0;
    integer mbox_cap_n = 0;
    always @(posedge clk) begin
        if (mbox_rx_valid) begin
            mbox_cap = mbox_rx_data;
            mbox_cap_n = mbox_cap_n + 1;
        end
    end

    // SPI master model
    reg [7:0] mosi_buf [0:260];
    reg [7:0] miso_buf [0:260];
    task spi_frame;
        input integer nbytes;
        integer b, i;
        reg [7:0] inb;
        begin
            spi_ss_n = 0;
            #(SCK_HALF_NS);
            for (b = 0; b < nbytes; b = b + 1) begin
                inb = 0;
                for (i = 7; i >= 0; i = i - 1) begin
                    spi_mosi = mosi_buf[b][i];
                    #(SCK_HALF_NS);
                    spi_sck = 1;
                    inb[i] = spi_miso;
                    #(SCK_HALF_NS);
                    spi_sck = 0;
                end
                miso_buf[b] = inb;
            end
            #(SCK_HALF_NS);
            spi_ss_n = 1;
            #(SCK_HALF_NS * 2);
        end
    endtask

    task status_frame;
        begin
            mosi_buf[0] = 8'h00; mosi_buf[1] = 8'h00;
            spi_frame(2);
        end
    endtask

    integer i, bad;
    initial begin
`ifdef DUMP
        $dumpfile("tb_bridge_core.vcd");
        $dumpvars(0, tb_bridge_core);
`endif
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);
        check(irq_n === 1'b1, "irq_n idle high");
        check(irq_fast_n === 1'b1, "irq_fast_n idle high");
        check(tx_ready === 1'b1, "tx_ready idle high");

        // STATUS: version=2, tx empty, rx space
        status_frame;
        check(miso_buf[0] == 8'b0100_0011, "STATUS idle bits v3");
        check(miso_buf[1] == 8'd0, "STATUS tx_avail 0");

        // WRITE 4 bytes, user accepts each byte
        cap_n = 0; rx_ready_r = 1;
        mosi_buf[0] = 8'h03; mosi_buf[1] = 8'd4;
        mosi_buf[2] = 8'h11; mosi_buf[3] = 8'h22;
        mosi_buf[4] = 8'h33; mosi_buf[5] = 8'h44;
        spi_frame(6);
        repeat (5) @(posedge clk);
        check(cap_n == 4, "WRITE rx count");
        check(cap[0]==8'h11 && cap[1]==8'h22 && cap[2]==8'h33
              && cap[3]==8'h44, "WRITE rx data");
        rx_ready_r = 0;

        // WRITE overflow: user stalls, only first byte held, rest dropped
        cap_n = 0; rx_ready_r = 0;
        mosi_buf[0] = 8'h03; mosi_buf[1] = 8'd4;
        mosi_buf[2] = 8'hA0; mosi_buf[3] = 8'hA1;
        mosi_buf[4] = 8'hA2; mosi_buf[5] = 8'hA3;
        spi_frame(6);
        repeat (5) @(posedge clk);
        check(rx_valid === 1'b1 && rx_data == 8'hA0, "overflow holds first");
        check(cap_n == 0, "overflow no accept while stalled");
        status_frame;
        check(miso_buf[0][4] === 1'b1, "rx overflow sticky set");
        check(miso_buf[0][6] === 1'b0, "rx space bit clear while full");
        status_frame;
        check(miso_buf[0][4] === 1'b0, "rx overflow cleared by STATUS");
        rx_ready_r = 1;
        repeat (5) @(posedge clk);
        check(cap_n == 1 && cap[0] == 8'hA0, "held byte accepted after");
        rx_ready_r = 0;

        // TX preload 1 byte via handshake, irq_n, READ it back
        src[0] = 8'hA1; src_n = 1; src_idx = 0; src_en = 1;
        repeat (5) @(posedge clk);
        check(src_idx == 1, "TX byte captured");
        check(irq_n === 1'b0, "irq_n asserted on TX holding");
        check(tx_ready === 1'b0, "tx_ready low while full");
        mosi_buf[0] = 8'h02; mosi_buf[1] = 8'd1; mosi_buf[2] = 0;
        spi_frame(3);
        check(miso_buf[0][7] === 1'b1, "READ status tx available");
        check(miso_buf[1] == 8'd1, "READ tx_avail 1");
        check(miso_buf[2] == 8'hA1, "READ data");
        src_en = 0;
        repeat (3) @(posedge clk);
        check(irq_n === 1'b1, "irq_n released after drain");

        // READ burst 16 bytes, user refills holding reg between bytes
        for (i = 0; i < 16; i = i + 1) src[i] = 8'h40 + i[7:0];
        src_n = 16; src_idx = 0; src_en = 1;
        repeat (5) @(posedge clk);
        mosi_buf[0] = 8'h02; mosi_buf[1] = 8'd16;
        for (i = 0; i < 16; i = i + 1) mosi_buf[2+i] = 0;
        spi_frame(18);
        bad = 0;
        for (i = 0; i < 16; i = i + 1)
            if (miso_buf[2+i] !== (8'h40 + i[7:0])) bad = bad + 1;
        check(bad == 0, "READ burst refill data");
        check(src_idx == 16, "READ burst source consumed");
        src_en = 0;

        // XFER burst with echo user logic: 2-byte-delay echo (RX hold
        // -> TX capture -> MISO commit), first two response bytes are
        // underrun 0x00, last two bytes stay in the holding registers
        echo_en = 1;
        mosi_buf[0] = 8'h01; mosi_buf[1] = 8'd8;
        for (i = 0; i < 8; i = i + 1) mosi_buf[2+i] = 8'h60 + i[7:0];
        spi_frame(10);
        check(miso_buf[2] == 8'h00 && miso_buf[3] == 8'h00,
              "XFER echo head underrun");
        bad = 0;
        for (i = 2; i < 8; i = i + 1)
            if (miso_buf[2+i] !== (8'h60 + (i-2))) bad = bad + 1;
        check(bad == 0, "XFER echo delayed data");
        repeat (5) @(posedge clk);
        check(irq_n === 1'b0, "XFER echo tail held irq");
        // Drain tail: READ gets 0x66, echo moves 0x67 RX->TX, READ it
        mosi_buf[0] = 8'h02; mosi_buf[1] = 8'd1; mosi_buf[2] = 0;
        spi_frame(3);
        check(miso_buf[2] == 8'h66, "XFER echo tail read 1");
        repeat (5) @(posedge clk);
        spi_frame(3);
        check(miso_buf[2] == 8'h67, "XFER echo tail read 2");
        echo_en = 0;
        repeat (3) @(posedge clk);
        check(irq_n === 1'b1 && rx_valid === 1'b0, "echo fully drained");

        // Underrun: READ 2 from empty, then STATUS bit3
        mosi_buf[0] = 8'h02; mosi_buf[1] = 8'd2;
        mosi_buf[2] = 0; mosi_buf[3] = 0;
        spi_frame(4);
        check(miso_buf[2]==0 && miso_buf[3]==0, "underrun zeros");
        status_frame;
        check(miso_buf[0][3] === 1'b1, "underrun status bit");

        // MBOX round trip + event irq
        @(posedge clk); mbox_event = 1;
        @(posedge clk); mbox_event = 0;
        repeat (3) @(posedge clk);
        check(irq_fast_n === 1'b0, "irq_fast_n asserted on event");
        mbox_cap_n = 0;
        mosi_buf[0] = 8'h10; mosi_buf[1] = 8'd4;
        mosi_buf[2] = 8'h11; mosi_buf[3] = 8'h22;
        mosi_buf[4] = 8'h33; mosi_buf[5] = 8'h44;
        spi_frame(6);
        repeat (3) @(posedge clk);
        check(miso_buf[2]==8'hDE && miso_buf[3]==8'hAD
              && miso_buf[4]==8'hBE && miso_buf[5]==8'hEF,
              "MBOX response");
        check(mbox_cap_n==1 && mbox_cap==32'h1122_3344, "MBOX rx data");
        check(irq_fast_n === 1'b1, "irq_fast_n released after MBOX");

        // LEN=0 XFER and back-to-back frames
        mosi_buf[0] = 8'h01; mosi_buf[1] = 8'd0;
        spi_frame(2);
        check(miso_buf[0][2:0] == 3'd3, "LEN=0 version");
        src[0] = 8'h77; src_n = 1; src_idx = 0; src_en = 1;
        repeat (5) @(posedge clk);
        mosi_buf[0] = 8'h02; mosi_buf[1] = 8'd1; mosi_buf[2] = 0;
        spi_frame(3);
        check(miso_buf[2] == 8'h77, "back-to-back frame 1");
        src_en = 0;
        status_frame;
        check(miso_buf[1] == 8'd0, "back-to-back frame 2");

        // 255-byte WRITE, user accepts every byte
        cap_n = 0; rx_ready_r = 1;
        mosi_buf[0] = 8'h03; mosi_buf[1] = 8'd255;
        for (i = 0; i < 255; i = i + 1) mosi_buf[2+i] = i[7:0];
        spi_frame(257);
        repeat (10) @(posedge clk);
        check(cap_n == 255, "255B rx count");
        bad = 0;
        for (i = 0; i < 255; i = i + 1)
            if (cap[i] !== i[7:0]) bad = bad + 1;
        check(bad == 0, "255B rx data");
        rx_ready_r = 0;

        // REG write/read: 1st byte cmd+addr, 2nd data (7seg style)
        mosi_buf[0] = 8'h20 | 8'd5; mosi_buf[1] = 8'h5A;
        spi_frame(2);
        repeat (3) @(posedge clk);
        check(regs[5] == 8'h5A, "REG write stored");
        check(miso_buf[1] == 8'h00, "REG write returns old value");
        mosi_buf[0] = 8'h40 | 8'd5; mosi_buf[1] = 8'h00;
        spi_frame(2);
        check(miso_buf[1] == 8'h5A, "REG read value");
        mosi_buf[0] = 8'h20 | 8'd31; mosi_buf[1] = 8'hA5;
        spi_frame(2);
        mosi_buf[0] = 8'h40 | 8'd31; mosi_buf[1] = 8'h00;
        spi_frame(2);
        check(miso_buf[1] == 8'hA5, "REG addr31 read");
        check(regs[5] == 8'h5A, "REG addr isolation");

        // MBOX LEN mismatch: LEN=0 but 4 payload bytes -> no rx_valid
        mbox_cap_n = 0;
        mosi_buf[0] = 8'h10; mosi_buf[1] = 8'd0;
        mosi_buf[2] = 8'h11; mosi_buf[3] = 8'h22;
        mosi_buf[4] = 8'h33; mosi_buf[5] = 8'h44;
        spi_frame(6);
        repeat (3) @(posedge clk);
        check(mbox_cap_n == 0, "MBOX LEN mismatch ignored");

        // Early CS rise mid-frame, then normal STATUS still works
        mosi_buf[0] = 8'h03; mosi_buf[1] = 8'd4; mosi_buf[2] = 8'h99;
        spi_frame(3);
        repeat (3) @(posedge clk);
        status_frame;
        check(miso_buf[0][2:0] == 3'd3, "STATUS after early CS rise");

        if (errors == 0) begin
            $display("PASS errors=0");
            $finish;
        end else begin
            $display("FAIL errors=%0d", errors);
            $fatal(1, "tb_bridge_core failed");
        end
    end
endmodule

`default_nettype wire

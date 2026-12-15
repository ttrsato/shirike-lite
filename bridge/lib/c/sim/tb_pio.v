// tb_pio.v -- replay the waveform of src/bridge_spi.pio against the FPGA side
// of the loopback design (RTL or post-synthesis netlist). See README.md.
//
// Waveform: "out pins,1 side 0 ; nop side 1 [1] ; in pins,1 side 0" clocked
// from a 125 MHz system clock through the 16.8 fractional divider DIV256.
// MISO is taken 16 ns (2-flop input synchronizer) plus SKEW ns before the SCK
// fall. SKEW stands for extra MISO delay, 0..40. EARLY=1 takes MISO at the
// exact rising edge instead (no synchronizer delay, so kinder than hardware).
// PHASE shifts the start against the 50 MHz FPGA clock, 0..19 ns.
// Gate and wire delays are not modelled.
`timescale 1ns/1ns
module tb_pio;
    parameter DIV256 = 1000;   // 8 MHz
    parameter SKEW = 0;
    parameter EARLY = 0;
    parameter PHASE = 0;

    reg clk = 0;
    always #10 clk = ~clk;
    reg rst_n = 0, ss = 1, sck = 0, mosi = 0;
    wire miso;
    top dut (.clk(clk), .rst_n(rst_n), .clk_en(), .spi_ss_n(ss), .spi_sck(sck),
             .spi_mosi(mosi), .spi_miso(miso), .spi_miso_en(), .irq_n(),
             .irq_n_oe(), .irq_fast_n(), .irq_fast_n_oe());

    integer icount = 0;          // PIO instruction cycles so far
    function integer dur(input integer n); // length of n cycles from icount
        dur = ((((icount + n) * DIV256) / 256) - ((icount * DIV256) / 256)) * 8;
    endfunction

    reg [7:0] tx [0:260], rx [0:260];
    integer errors = 0;

    task frame(input integer n);
        integer b, i, d;
        reg [7:0] v;
        begin
            ss = 0;
            #256;
            for (b = 0; b < n; b = b + 1) begin
                for (i = 7; i >= 0; i = i - 1) begin
                    mosi = tx[b][i];
                    d = dur(1); icount = icount + 1; #(d);
                    sck = 1;
                    d = dur(2); icount = icount + 2;
                    if (EARLY) begin
                        v[i] = miso;   // value 16 ns before the rise
                        #(d);
                    end else begin
                        #(d - 16 - SKEW);
                        v[i] = miso;
                        #(16 + SKEW);
                    end
                    sck = 0;
                    d = dur(1); icount = icount + 1; #(d);
                end
                rx[b] = v;
            end
            #256;
            ss = 1;
            #(512 + 7);
        end
    endtask

    task check(input ok, input [8*24-1:0] what);
        if (ok !== 1'b1) begin
            errors = errors + 1;
            if (errors < 4) $display("  mismatch: %0s", what);
        end
    endtask

    initial begin #40000000; $display("RESULT errors=timeout"); $finish; end
    initial if (SKEW < 0 || SKEW > 40) begin
        $display("RESULT errors=bad-SKEW"); $finish;
    end

    integer f, i, k;
    reg [31:0] prev, val;
    reg [7:0] pat [0:254];
    initial begin
        for (i = 0; i < 255; i = i + 1) pat[i] = i * 29 + 7;
        #(100 + PHASE);
        rst_n = 1;
        #200;

        tx[0] = 8'h00; tx[1] = 0; frame(2);
        check(rx[0][2:0] == 3'd3, "version");

        // stream echo, 2 bytes late, back-to-back bytes
        for (f = 0; f < 4; f = f + 1) begin
            tx[0] = 8'h01; tx[1] = 255;
            for (i = 0; i < 255; i = i + 1) tx[2+i] = pat[i];
            frame(257);
            if (f > 0) begin
                check(rx[2] === pat[253] && rx[3] === pat[254], "echo head");
                for (i = 0; i < 253; i = i + 1) check(rx[4+i] === pat[i], "echo body");
                check(rx[0][4] === 1'b0, "overflow");
            end
        end

        // mailbox: answer is previous value + 1
        prev = 32'h12345678;
        for (f = 0; f < 9; f = f + 1) begin
            val = (f == 0) ? prev : 32'hA5C30F69 * f;
            tx[0] = 8'h10; tx[1] = 4;
            {tx[2], tx[3], tx[4], tx[5]} = val;
            frame(6);
            if (f > 0) begin
                check({rx[2], rx[3], rx[4], rx[5]} === prev + 1, "mbox");
                prev = val;
            end
        end

        // registers
        for (k = 0; k < 8; k = k + 1) begin
            tx[0] = 8'h20 | k; tx[1] = 8'hC3 ^ (k * 37); frame(2);
        end
        for (k = 0; k < 8; k = k + 1) begin
            tx[0] = 8'h40 | k; tx[1] = 0; frame(2);
            val = 8'hC3 ^ (k * 37);
            check(rx[1] === val[7:0], "reg");
        end

        $display("RESULT errors=%0d", errors);
        $finish;
    end
endmodule

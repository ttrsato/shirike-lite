// tb_top.v -- self-checking TB for bridge_loopback module top
// (works with the RTL and with the post-synth netlist). No VCD.
//
// RTL:     iverilog -g2012 -s tb_top ffpga/sim/tb_top.v ffpga/src/top.v ffpga/lib/*.v
// Netlist: iverilog -g2012 -s tb_top ffpga/sim/tb_top.v ffpga/build/post_synth_results.v \
//            "<Go Configure app>/Contents/MacOS/external/yosys/v37/share/xilinx/cells_sim.v"
// SCK:     -Ptb_top.SCK_HALF_NS=125 (4MHz, default) / 83 (6MHz) / 500 (1MHz)
`timescale 1ns/1ps
module tb_top;
    parameter SCK_HALF_NS = 125;
    reg clk = 0, rst_n = 0;
    always #10 clk = ~clk;
    reg ss = 1, sck = 0, mosi = 0;
    wire miso, miso_en, clk_en, irq_n, irq_fast_n, o1, o2;
    top dut (.clk(clk), .rst_n(rst_n), .clk_en(clk_en), .spi_ss_n(ss), .spi_sck(sck),
             .spi_mosi(mosi), .spi_miso(miso), .spi_miso_en(miso_en),
             .irq_n(irq_n), .irq_n_oe(o1), .irq_fast_n(irq_fast_n), .irq_fast_n_oe(o2));

    reg [7:0] tx [0:300], rx [0:300];
    task frame(input integer n);
        integer b, i; reg [7:0] v;
        begin
            ss = 0; #(1000);
            for (b = 0; b < n; b = b + 1) begin
                for (i = 7; i >= 0; i = i - 1) begin
                    mosi = tx[b][i]; #(SCK_HALF_NS);
                    sck = 1; v[i] = miso; #(SCK_HALF_NS); sck = 0;
                end
                rx[b] = v;
            end
            #(1000); ss = 1; #(2000);
        end
    endtask

    integer errors = 0, i, bad;
    task check(input ok, input [8*40-1:0] name);
        if (ok !== 1'b1) begin errors = errors + 1; $display("  FAIL: %0s", name); end
    endtask

    reg [7:0] got;
    task reg_write(input [4:0] a, input [7:0] d);
        begin tx[0] = 8'h20 | a; tx[1] = d; frame(2); got = rx[1]; end
    endtask
    task reg_read(input [4:0] a);
        begin tx[0] = 8'h40 | a; tx[1] = 0; frame(2); got = rx[1]; end
    endtask

    task mbox(input [31:0] d);
        begin tx[0] = 8'h10; tx[1] = 4; {tx[2],tx[3],tx[4],tx[5]} = d; frame(6); end
    endtask
    task mbox_test(input [31:0] v);
        reg [31:0] r;
        begin
            mbox(v); mbox(0); r = {rx[2],rx[3],rx[4],rx[5]};
            $display("  mbox %h -> %h", v, r);
            check(r === v + 32'd1, "mbox response");
        end
    endtask

    initial begin
        #200 rst_n = 1; #200;
        tx[0] = 0; tx[1] = 0; frame(2);
        $display("  status=%h avail=%h", rx[0], rx[1]);
        check(rx[0] === 8'h43 && rx[1] === 8'h00, "status idle v3");

        // same order as rp2040/test_reg_single.py
        reg_write(5, 8'h5A);
        $display("  reg_write(5,5a) old=%h (power-up value, not checked)", got);
        reg_read(5);  check(got === 8'h5A, "reg5 read");
        reg_write(7, 8'hA5);
        reg_read(7);  check(got === 8'hA5, "reg7 read");
        reg_read(5);  check(got === 8'h5A, "reg5 unchanged");

        // all 8 registers: write, old value on rewrite, isolation
        for (i = 0; i < 8; i = i + 1) reg_write(i, 8'h10 + i);
        for (i = 0; i < 8; i = i + 1) begin
            reg_write(i, 8'hC0 + i); check(got === 8'h10 + i, "write returns old value");
        end
        for (i = 7; i >= 0; i = i - 1) begin
            reg_read(i); check(got === 8'hC0 + i, "reg read back");
            check(rx[0] === 8'h43, "status byte on reg frame");
        end
        // top decodes addr[2:0] only: address 13 aliases register 5
        reg_read(13); check(got === 8'hC5, "addr alias 13 -> 5");
        $display("  reg channel done, errors so far=%0d", errors);

        mbox_test(32'h0); mbox_test(32'h12345678); mbox_test(32'hFFFFFFFF);

        tx[0] = 8'h01; tx[1] = 34;
        for (i = 0; i < 34; i = i + 1) tx[2+i] = (i < 32) ? i + 1 : 0;
        frame(36);
        check(rx[2] === 8'h00 && rx[3] === 8'h00, "echo head underrun");
        bad = 0; for (i = 0; i < 32; i = i + 1) if (rx[4+i] !== i + 1) bad = bad + 1;
        $display("  echo mismatches=%0d/32", bad);
        check(bad == 0, "echo data");
        $display("  irq_n=%b irq_fast_n=%b", irq_n, irq_fast_n);
        check(irq_n === 1'b0 && irq_fast_n === 1'b0, "irq state after echo/mbox");

        // reg channel still works with stream data held
        reg_read(2); check(got === 8'hC2, "reg read after stream");
        tx[0] = 0; tx[1] = 0; frame(2);
        $display("  status after test=%h avail=%h", rx[0], rx[1]);
        // 0x83: TX full, RX full, no underrun (cleared by the reg frame above)
        check(rx[0] === 8'h83 && rx[1] === 8'h01, "final status");

        if (errors == 0) $display("PASS errors=0"); else $display("FAIL errors=%0d", errors);
        $finish;
    end
endmodule

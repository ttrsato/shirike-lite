`timescale 1ns/1ps
// tb_top.v -- self-checking TB for the integrated bridge (sck_sync/integ top).
// RTL and post-synthesis netlist. Prints PASS/FAIL + error count only (plus a
// line per failed check); no VCD.
//
//   RTL:     iverilog -g2012 -s tb_top -Ptb_top.SCK_SYNC=1 ... tb_top.v top.v lib/fpga/*.v
//   Netlist: iverilog -g2012 -DNETLIST -s tb_top ... tb_top.v post_synth_results.v cells_sim.v
//            (the netlist has no parameters: pass the same EN_* / SCK_SYNC for the
//             skipped checks; the netlist itself is built for one configuration)
//
// SCK_SYNC=1 : the master reads MISO just before the SCK rise (LEAD ns before
//              it), REG frames are 3 bytes. SCK_SYNC=0: the master reads MISO at
//              the end of the High phase (like the PIO "late" layout), REG
//              frames are 2 bytes.
// HALF = SCK half period ns (62.5 = 8MHz, 32 = 15.6MHz, 20 = 25MHz).
// PHASE = offset of every frame start against the 50MHz clock; LAC_DLY = clock
// tree delay SCK -> lac0_clk; GUARD = CS fall to the first low phase; GAP = CS
// high time. The master changes MOSI right after the SCK fall.
module tb_top;
    parameter SCK_SYNC = 1;
    parameter EN_S = 1, EN_M = 1, EN_R = 1;
    parameter REG_DW = 8;               // data bits the top stores per register
    localparam [7:0] RMASK = 8'hFF >> (8 - REG_DW);
    parameter real HALF = 32.0;
    parameter real PHASE = 0.0;
    parameter real LAC_DLY = 3.0;
    parameter real GUARD = 100.0;
    parameter real GAP = 300.0;
    parameter real LEAD = 0.0;
    reg clk = 0, rst_n = 1;
    always #10 clk = ~clk;
    reg ss = 0, sck = 0, mosi = 0;   // ss: 0->1 below gives the async reset an edge in simulation
    wire miso, miso_en, clk_en, irq_n, irq_fast_n, o1, o2, ref_lac0_clk, lac0_en;
    wire lac0_clk;
    assign #(LAC_DLY) lac0_clk = ref_lac0_clk & lac0_en;
`ifdef NETLIST
    top dut (
`else
    top #(.ENABLE_STREAM(EN_S), .ENABLE_MBOX(EN_M), .ENABLE_REG(EN_R), .SCK_SYNC(SCK_SYNC), .REG_DW(REG_DW)) dut (
`endif
             .clk(clk), .rst_n(rst_n), .clk_en(clk_en), .spi_ss_n(ss), .spi_sck(sck),
             .spi_mosi(mosi), .spi_miso(miso), .spi_miso_en(miso_en),
             .ref_lac0_clk(ref_lac0_clk), .lac0_en(lac0_en), .lac0_clk(lac0_clk),
             .irq_n(irq_n), .irq_n_oe(o1), .irq_fast_n(irq_fast_n), .irq_fast_n_oe(o2));

    reg [7:0] tx [0:300], rx [0:300];
    integer stall_ns = 0;   // extra Low time after bit 3 of every byte
    // nbits < 0: whole bytes (n). nbits >= 0: stop after nbits bits, CS rises
    // abort_dly ns after the last fall (or after the last rise when hi_abort).
    task frame_x(input integer n, input integer nbits, input real abort_dly, input integer hi_abort);
        integer b, i, k, total; reg [7:0] v;
        begin
            #(PHASE);
            ss = 0; #(GUARD);
            total = (nbits < 0) ? n * 8 : nbits;
            k = 0;
            for (b = 0; k < total; b = b + 1) begin
                v = 8'hxx;
                for (i = 7; i >= 0 && k < total; i = i - 1) begin
                    mosi = tx[b][i];
                    if (i == 4 && stall_ns > 0) #(stall_ns);
                    if (SCK_SYNC) begin
                        #(HALF - LEAD); v[i] = miso; #(LEAD);   // just before the rise
                        sck = 1; k = k + 1;
                        if (k == total && hi_abort) begin
                            #(abort_dly); ss = 1; #(HALF); sck = 0; #(GAP);
                        end else begin
                            #(HALF); sck = 0;
                        end
                    end else begin
                        #(HALF); sck = 1; k = k + 1;
                        if (k == total && hi_abort) begin
                            #(abort_dly); v[i] = miso; ss = 1; #(HALF); sck = 0; #(GAP);
                        end else begin
                            #(HALF - 1.0); v[i] = miso; #(1.0); sck = 0;   // end of the High phase
                        end
                    end
                end
                rx[b] = v;
            end
            if (!(nbits >= 0 && hi_abort)) begin
                if (nbits >= 0) #(abort_dly); else #(HALF);
                ss = 1; #(GAP);
            end
        end
    endtask
    task frame(input integer n); frame_x(n, -1, 0.0, 0); endtask

    integer errors = 0, i, bad;
    task check(input ok, input [8*44-1:0] name);
        if (ok !== 1'b1) begin errors = errors + 1; $display("  FAIL: %0s (t=%0t)", name, $time); end
    endtask
    task status(input [7:0] exp_st, input [7:0] exp_av, input [8*30-1:0] name);
        begin
            tx[0] = 0; tx[1] = 0; frame(2);
            if (rx[0] !== exp_st || rx[1] !== exp_av) begin
                errors = errors + 1;
                $display("  FAIL: STATUS %0s got %h/%h want %h/%h", name, rx[0], rx[1], exp_st, exp_av);
            end
        end
    endtask
    task do_reset; begin rst_n = 0; #100; rst_n = 1; #200; end endtask
    task echo_test(input integer len, input [7:0] seed);
        integer j, bd;
        begin
            tx[0] = 8'h01; tx[1] = len;
            for (j = 0; j < len; j = j + 1) tx[2+j] = (j < len - 2) ? ((j * 7 + seed) & 8'hFF) : 8'h00;
            frame(len + 2);
            check(rx[2] === 8'h00 && rx[3] === 8'h00, "echo head underrun");
            bd = 0; for (j = 0; j < len - 2; j = j + 1) if (rx[4+j] !== tx[2+j]) bd = bd + 1;
            if (bd != 0) $display("  echo len=%0d mismatches=%0d", len, bd);
            check(bd == 0, "echo data");
        end
    endtask

    // REG frame: SCK_SYNC=1 -> 3 bytes (cmd, dummy, value), else 2 bytes (cmd, value).
    // Returns the register value from the response (old value on a write).
    reg [7:0] reg_resp;
    task reg_frame(input [7:0] cmd, input [7:0] val);
        begin
            tx[0] = cmd;
            if (SCK_SYNC) begin
                tx[1] = 8'hA5; tx[2] = val; frame(3);
                reg_resp = rx[2];
                check(rx[1] === rx[0], "reg byte 1 is STATUS");
            end else begin
                tx[1] = val; frame(2);
                reg_resp = rx[1];
            end
        end
    endtask

    reg [7:0] regmodel [0:31];
    integer a, pass;
    task reg_all;
        begin
            for (a = 0; a < 32; a = a + 1) regmodel[a] = 8'h00;
            for (pass = 0; pass < 3; pass = pass + 1) begin
                for (a = 0; a < 32; a = a + 1) begin
                    reg_frame(8'h20 | a[4:0], (a * 7 + 3 + pass * 53) & 8'hFF);
                    check(reg_resp === regmodel[a], "reg write returns old");
                    regmodel[a] = (a * 7 + 3 + pass * 53) & RMASK;
                end
                for (a = 31; a >= 0; a = a - 1) begin
                    reg_frame(8'h40 | a[4:0], 8'h00);
                    check(reg_resp === regmodel[a], "reg read value");
                end
            end
            // read does not modify (the data byte is ignored)
            reg_frame(8'h40 | 5'd9, 8'hFF);
            reg_frame(8'h40 | 5'd9, 8'h00);
            check(reg_resp === regmodel[9], "reg read ignores data");
            // write then immediately read back the same address
            reg_frame(8'h20 | 5'd17, 8'hC9);
            reg_frame(8'h40 | 5'd17, 8'h00);
            check(reg_resp === (8'hC9 & RMASK), "reg write-then-read");
            regmodel[17] = 8'hC9 & RMASK;
        end
    endtask

    integer ok_mb;
    initial begin
        #20 ss = 1; #30 rst_n = 0; #250 rst_n = 1; #300;   // a real reset edge
        // ---- STATUS, TX_AVAIL ----
        status(8'h43, 8'h00, "idle");
        check(irq_n === 1'b1, "irq_n idle high");
        check(irq_fast_n === 1'b1, "irq_fast_n idle high");

        if (EN_S) begin
            // ---- WRITE one byte, loopback moves it to TX; READ it back ----
            tx[0] = 8'h03; tx[1] = 1; tx[2] = 8'h5A; frame(3);
            check(rx[2] === 8'h00, "write response 0");
            check(irq_n === 1'b0, "irq_n low with TX byte");
            status(8'hC3, 8'h01, "tx full after write");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
            check(rx[1] === 8'h01 && rx[2] === 8'h5A, "read returns 5A, avail=1");
            status(8'h43, 8'h00, "empty after read");
            check(irq_n === 1'b1, "irq_n high again");
            // READ with nothing: len 0 (no underrun), len 2 (underrun)
            tx[0] = 8'h02; tx[1] = 0; frame(2);
            status(8'h43, 8'h00, "read len0 no underrun");
            tx[0] = 8'h02; tx[1] = 2; tx[2] = 0; tx[3] = 0; frame(4);
            check(rx[2] === 8'h00 && rx[3] === 8'h00, "read empty = 0");
            status(8'h4B, 8'h00, "underrun flag");
            status(8'h43, 8'h00, "underrun cleared");
        end

        // ---- unknown command is a no-op ----
        tx[0] = 8'h7F; tx[1] = 3; tx[2] = 1; tx[3] = 2; tx[4] = 3; tx[5] = 4; frame(5);
        check(rx[1] === 8'h00 && rx[2] === 0 && rx[3] === 0 && rx[4] === 0, "unknown cmd");
        status(8'h43, 8'h00, "after unknown cmd");

        // ---- MBOX: response = previous value + 1 (loopback), irq_fast_n ----
        tx[0] = 8'h10; tx[1] = 4; tx[2] = 8'h11; tx[3] = 8'h22; tx[4] = 8'h33; tx[5] = 8'h44; frame(6);
        if (EN_M) begin
            check(rx[2] === 8'h00 && rx[3] === 8'h00 && rx[4] === 8'h00 && rx[5] === 8'h00, "mbox first response 0");
            #200;
            check(irq_fast_n === 1'b0, "irq_fast_n low after mbox");
            // the response is the value received in the previous MBOX frame
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 8'h00; tx[3] = 8'h00; tx[4] = 8'h00; tx[5] = 8'h01; frame(6);
            check(rx[2] === 8'h11 && rx[3] === 8'h22 && rx[4] === 8'h33 && rx[5] === 8'h44, "mbox response = previous value");
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 8'hFF; tx[3] = 8'hFF; tx[4] = 8'hFF; tx[5] = 8'hFF; frame(6);
            check(rx[2] === 8'h00 && rx[3] === 8'h00 && rx[4] === 8'h00 && rx[5] === 8'h01, "mbox response 00000001");
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 8'h00; tx[3] = 8'h00; tx[4] = 8'h00; tx[5] = 8'h00; frame(6);
            check(rx[2] === 8'hFF && rx[3] === 8'hFF && rx[4] === 8'hFF && rx[5] === 8'hFF, "mbox response FFFFFFFF");
            // a frame with LEN != 4 is invalid: nothing received, extra bytes read 0
            tx[0] = 8'h10; tx[1] = 3; tx[2] = 8'h01; tx[3] = 8'h02; tx[4] = 8'h03; frame(5);
            tx[0] = 8'h10; tx[1] = 6; tx[2] = 8'h01; tx[3] = 8'h02; tx[4] = 8'h03; tx[5] = 8'h04; tx[6] = 8'h05; tx[7] = 8'h06; frame(8);
            check(rx[2] === 8'h00 && rx[3] === 8'h00 && rx[4] === 8'h00 && rx[5] === 8'h00, "mbox after invalid frames is still 0");
            check(rx[6] === 8'h00 && rx[7] === 8'h00, "mbox bytes beyond 4 read 0");
            // aborted mbox frame (4 bytes of 6): no new value
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 8'h77; tx[3] = 8'h77; tx[4] = 8'h77; tx[5] = 8'h77;
            frame_x(6, 40, 2.0, 0);
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 0; tx[3] = 0; tx[4] = 0; tx[5] = 0; frame(6);
            check(rx[2] === 8'h00 && rx[3] === 8'h00 && rx[4] === 8'h00 && rx[5] === 8'h00, "mbox abort keeps old value");
        end else begin
            check(rx[2] === 8'h00 && rx[3] === 8'h00 && rx[4] === 8'h00 && rx[5] === 8'h00, "mbox disabled response 0");
            #200;
            check(irq_fast_n === 1'b1, "mbox disabled irq_fast_n high");
        end
        status(8'h43, 8'h00, "after mbox");

        // ---- REG: all 32 addresses ----
        if (EN_R) begin
            reg_all;
            // aborted write: the value byte never completes, no write
            tx[0] = 8'h20 | 5'd4; tx[1] = 8'h00; tx[2] = 8'hEE;
            if (SCK_SYNC) frame_x(3, 23, 2.0, 0);   // 7 bits of the value byte
            else begin tx[1] = 8'hEE; frame_x(2, 15, 2.0, 0); end
            reg_frame(8'h40 | 5'd4, 8'h00);
            check(reg_resp === regmodel[4], "reg aborted write ignored");
            // a 2-byte write in SCK_SYNC mode has no value byte: ignored
            if (SCK_SYNC) begin
                tx[0] = 8'h20 | 5'd5; tx[1] = 8'hEE; frame(2);
                reg_frame(8'h40 | 5'd5, 8'h00);
                check(reg_resp === regmodel[5], "reg 2-byte write ignored (sck)");
            end
            status(8'h43, 8'h00, "after reg");
        end else begin
            tx[0] = 8'h25; tx[1] = 8'h00; tx[2] = 8'h33; frame(3);
            check(rx[2] === 8'h00, "reg disabled: no response");
            tx[0] = 8'h45; tx[1] = 8'h00; tx[2] = 8'h00; frame(3);
            check(rx[2] === 8'h00, "reg disabled read: no response");
            status(8'h43, 8'h00, "after disabled reg");
        end

        if (EN_S) begin
            // ---- stream echo (2-byte delay) ----
            echo_test(34, 8'h01);
            status(8'h8B, 8'h01, "after echo");
            status(8'h83, 8'h01, "tail kept");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);   // collect the tail
            status(8'hC3, 8'h01, "rx tail moved to tx");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
            status(8'h43, 8'h00, "all drained");
            do_reset;
            echo_test(255, 8'h11);
            do_reset;
            // ---- SCK stopped mid-byte (stall); the conventional core does not allow it ----
            if (SCK_SYNC) begin
                stall_ns = 3000;
                echo_test(10, 8'h21);
                stall_ns = 0;
                do_reset;
            end
            // ---- frame aborts (each case from a fresh reset) ----
            tx[0] = 8'h01; tx[1] = 4; tx[2] = 8'hAA;
            frame_x(3, 3, 5.0, 0);              do_reset;   // 3 bits of CMD
            status(8'h43, 8'h00, "abort in cmd");
            frame_x(3, 13, 5.0, 0);             do_reset;   // 5 bits of LEN
            status(8'h43, 8'h00, "abort in len");
            tx[0] = 8'h03; tx[1] = 2; tx[2] = 8'hC1; tx[3] = 8'hC2;
            frame_x(3, 24, 2.0, 0);                          // exactly after payload 0
            status(8'hC3, 8'h01, "abort after byte boundary");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
            check(rx[2] === 8'hC1, "byte before abort kept");
            status(8'h43, 8'h00, "drained");
            if (SCK_SYNC) begin
                tx[0] = 8'h03; tx[1] = 2; tx[2] = 8'hD1; tx[3] = 8'hD2;
                frame_x(3, 24, LAC_DLY + 3.0, 1);            // CS rises 3ns after the clock tree delay (SCK still high)
                status(8'hC3, 8'h01, "abort right after rise 24");
                tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
                check(rx[2] === 8'hD1, "byte at rise 24 kept");
            end
            tx[0] = 8'h03; tx[1] = 2; tx[2] = 8'hE1; tx[3] = 8'hE2;
            frame_x(3, 28, 2.0, 0);                          // 4 bits into payload 1
            status(8'hC3, 8'h01, "abort inside payload 1");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
            check(rx[2] === 8'hE1, "payload 0 kept, partial dropped");
            status(8'h43, 8'h00, "clean after partial");
            // abort inside a TX payload: the byte shifted out is consumed
            tx[0] = 8'h03; tx[1] = 1; tx[2] = 8'hF7; frame(3);
            tx[0] = 8'h02; tx[1] = 2; tx[2] = 0; tx[3] = 0;
            frame_x(4, 21, 2.0, 0);                          // 5 bits into payload 0
            status(8'h43, 8'h00, "tx byte consumed by abort");
            echo_test(34, 8'h31);
            status(8'h8B, 8'h01, "after echo (post-abort)");
        end

        // ---- channels interleaved: REG / MBOX frames between stream frames ----
        if (EN_S && EN_R && EN_M) begin
            do_reset;
            tx[0] = 8'h03; tx[1] = 1; tx[2] = 8'h99; frame(3);        // byte in TX holding register
            reg_frame(8'h20 | 5'd1, 8'h12);
            tx[0] = 8'h10; tx[1] = 4; tx[2] = 1; tx[3] = 2; tx[4] = 3; tx[5] = 4; frame(6);
            status(8'hC3, 8'h01, "stream byte kept across reg/mbox");
            tx[0] = 8'h02; tx[1] = 1; tx[2] = 0; frame(3);
            check(rx[2] === 8'h99, "stream byte intact after reg/mbox");
            reg_frame(8'h40 | 5'd1, 8'h00);
            check(reg_resp === 8'h12, "reg intact after stream");
        end

        if (errors == 0) $display("PASS errors=0"); else $display("FAIL errors=%0d", errors);
        $finish;
    end
endmodule

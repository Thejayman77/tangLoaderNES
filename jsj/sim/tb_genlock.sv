// Genlock/timing/memory-generation test; exact 8:3 pixel/NES clock ratio.
// The source alternates the NTSC rendered odd-frame shortened pre-render line.
// PPU-like source stops while
// nes_pause is high. Every frame must be 640 lines, and from the first hold on
// the NES must be released in step every frame (locked) except while the menu
// pause holds it. Run: run_pause.sh
`timescale 1ns/1ps
module tb;
    reg clk = 0, pclk = 0;
    always #24 clk = ~clk;     // 21.6 MHz
    always #9 pclk = ~pclk;    // 57.6 MHz
    reg resetn = 0, plock = 0, pause_req = 0;
    wire nes_pause;

    integer epoch = 0;
    reg [1:0] div = 0;
    reg [8:0] cycle = 0, scanline = 0;
    always @(posedge clk) if (!(nes_pause && div == 2)) begin   // stall like nes.v (div n-1)
        div <= div + 1'd1;
        if (div == 3) begin
            if (cycle == ((scanline == 511 && epoch[0]) ? 339 : 340)) begin
                if (scanline == 511) epoch <= epoch + 1;
                cycle <= 0;
                scanline <= scanline == 260 ? 9'd511 : scanline == 511 ? 9'd0 : scanline + 1'd1;
            end else cycle <= cycle + 1'd1;
        end
    end

    wire [10:0] ox; wire [9:0] oy; wire locked;
    nes_video dut (
        .dim(1'b1), .hide_os(1'b0), .fb_en(1'b0), .fb_a(16'd0), .fb_we(1'b0), .fb_wd(6'd0), .fb_q(),   // save-state ports unused here
        .clk(clk), .resetn(resetn), .color(6'h12), .cycle(cycle), .scanline(scanline),
        .aspect(1'b0), .wide(1'b0), .smooth(1'b1), .pause_req(pause_req), .nes_pause(nes_pause), .nes_held(nes_pause && div == 2),
        .overlay(1'b0), .overlay_x(ox), .overlay_y(oy), .overlay_color(16'h0),
        .pclk(pclk), .sclk(1'b0), .plock(plock), .locked_led(locked), .dbg_clk(1'b0), .dbg_addr(8'h0), .dbg_data(),
        .tmds_clk_n(), .tmds_clk_p(), .tmds_d_n(), .tmds_d_p());

    integer frame = 0, lines = 0, bad = 0, seed = 1;
    integer tags [0:65535];
    time written [0:65535];
    integer display_epoch = -1, reads = 0, mixed_reads = 0;
    time margin = 64'h7fffffffffffffff;
    reg rel_q = 0;
    integer j;
    initial for (j=0;j<65536;j=j+1) begin tags[j]=-1; written[j]=0; end
    always @(posedge clk) if (dut.we && !dut.initializing) begin
        tags[dut.wa] <= epoch;
        written[dut.wa] <= $time;
    end
    always @(posedge pclk) begin
        rel_q <= dut.rel_t;
        if (dut.rel_t != rel_q) display_epoch <= epoch;
        if (!dut.rst) begin
            if (dut.hs_s0 !== !(dut.hc >= 1184 && dut.hc < 1320)) $fatal(1,"HS geometry");
            if (dut.vs_s0 !== ((dut.vc > 602 || (dut.vc == 602 && dut.hc >= 1184)) &&
                              (dut.vc < 608 || (dut.vc == 608 && dut.hc < 1184)))) $fatal(1,"VS alignment");
            if (dut.hc >= 1498 || dut.vc >= 640) $fatal(1,"output totals");
        end
        // Exactly the memory requests consumed by the two-row preparer.
        // During pause a partially updated frozen framebuffer is intentional;
        // check steady running plus recovery after the final pause.
        if (((frame >= 3 && frame <= 5) || frame >= 26) && dut.val_d1 && !dut.rst) begin
            reads <= reads + 1;
            if (tags[dut.ra] != display_epoch) begin
                if (mixed_reads < 4) $display("row %0d col %0d: epoch %0d expected %0d",dut.ra[15:8],dut.ra[7:0],tags[dut.ra],display_epoch);
                mixed_reads <= mixed_reads + 1;
            end
            if ($time - written[dut.ra] < margin) margin <= $time - written[dut.ra];
        end
    end
    reg vs_q = 0, np_q = 0;
    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        #1000 plock = 1;
        #5000 resetn = 1;
    end
    // pause/resume cycles at odd moments
    initial begin
        wait (frame == 6);  #(seed * 1234567 % 9000000) pause_req = 1;
        wait (frame == 12); #(seed * 7654321 % 9000000) pause_req = 0;
        wait (frame == 16); #(seed * 3333331 % 9000000) pause_req = 1;
        wait (frame == 20); #(seed * 5555557 % 9000000) pause_req = 0;
        wait (frame == 24); pause_req = 1; #50000 pause_req = 0;      // quick toggle
    end
    integer fz_line = 0, fz_frame = 0, fz_l = 0, fz_f = 0;   // frozen clocks this frame: scanline / frame holds
    always @(posedge clk) begin
        if (nes_pause && div == 2) begin
            if (dut.fhold) fz_frame <= fz_frame + 1; else fz_line <= fz_line + 1;
        end
        if (scanline == 9'd100 && cycle == 0 && div == 0) begin   // once per NES frame
            fz_l <= fz_line; fz_f <= fz_frame; fz_line <= 0; fz_frame <= 0;
        end
        np_q <= nes_pause;
        if (nes_pause != np_q && (dut.fhold || np_q && !dut.lhold && pause_req))
            $display("  nes_pause=%0d at scanline %0d cycle %0d (screen line %0d)", nes_pause, scanline, cycle, dut.vc);
    end
    always @(posedge pclk) begin
        vs_q <= dut.vs3;
        if (dut.hc == 0) lines <= lines + 1;
        if (dut.vs3 && !vs_q) begin
            $display("frame %0d: %0d lines%s%s, frozen clocks: %0d scanline + %0d frame", frame, lines,
                     locked ? " genlocked" : "", nes_pause ? " (paused)" : "", fz_l, fz_f);
            if (frame > 0 && lines != 640) bad = bad + 1;
            lines <= 0;
            frame <= frame + 1;
            if (frame >= 3 && frame <= 5 || frame >= 26) if (!locked) begin
                bad = bad + 1; $display("  not genlocked");
            end
            if (frame == 30) begin
                if (bad || mixed_reads || reads < 100000) $fatal(1,"FAIL: timing=%0d mixed=%0d reads=%0d",bad,mixed_reads,reads);
                $display("PASS: %0d pixel reads correctly tagged; minimum write/read margin %0d machine clocks; aligned 1498x640 sync",reads,margin/48);
                $finish;
            end
        end
    end
    initial begin #800000000; $fatal(1,"timeout"); end
endmodule

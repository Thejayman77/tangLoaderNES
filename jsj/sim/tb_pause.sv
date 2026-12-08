// Hold/pause test for jsj/rtl/nes_video.sv: the PPU-like source stops while
// nes_pause is high. Every frame must be 640 lines, and from the first hold on
// the NES must be released in step every frame (locked) except while the menu
// pause holds it. Run: run_pause.sh
`timescale 1ns/1ps
module tb;
    reg clk = 0, pclk = 0;
    always #23.148 clk = ~clk;     // 21.6 MHz
    always #8.681 pclk = ~pclk;    // 57.6 MHz
    reg resetn = 0, plock = 0, pause_req = 0;
    wire nes_pause;

    reg [1:0] div = 0;
    reg [8:0] cycle = 0, scanline = 0;
    always @(posedge clk) if (!(nes_pause && div == 2)) begin   // stall like nes.v (div n-1)
        div <= div + 1'd1;
        if (div == 3) begin
            if (cycle == 340) begin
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
                if (bad) $display("FAIL: %0d frames off length", bad); else $display("PASS");
                $finish;
            end
        end
    end
endmodule

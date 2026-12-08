// Testbench for jsj/rtl/nes_video.sv. A PPU-like timing source draws a
// fixed pattern; one DVI frame (the active area between two vsyncs) is
// written as a PPM, and frame lengths are printed to check the genlock.
// Plusargs: +aspect=0|1|2 +smooth=0|1 +hide=0|1 +out=file.ppm
`timescale 1ns/1ps
module tb;
    reg clk = 0, pclk = 0, sclk = 0;
    always #23.148 clk = ~clk;     // 21.6 MHz
    always #8.681 pclk = ~pclk;    // 57.6 MHz
    reg resetn = 0, plock = 0;
    reg smooth = 1, hide = 0;
    integer aspect = 0;     // 0 8:7, 1 4:3, 2 stretch

    // PPU-like counters: dot every 4 clk, 341 dots, scanlines 0..260 then 511
    reg [1:0] div = 0;
    reg [8:0] cycle = 0, scanline = 0;
    wire nes_pause;
    always @(posedge clk) if (!(nes_pause && div == 2)) begin   // held like nes.v
        div <= div + 1'd1;
        if (div == 3) begin
            if (cycle == 340) begin
                cycle <= 0;
                scanline <= scanline == 260 ? 9'd511 : scanline == 511 ? 9'd0 : scanline + 1'd1;
            end else cycle <= cycle + 1'd1;
        end
    end
    // pattern: must match check_video.py
    wire [7:0] x = cycle[7:0], y = scanline[7:0];
    wire [5:0] color = (y < 8 || y > 231) ? 6'h30 :        // white bands top and bottom
                       (x < 8 || x > 247) ? 6'h2A :        // green bands left and right
                       (x[0] ^ y[0]) ? 6'h16 : 6'h12;      // red/blue 1-pixel checker

    wire [10:0] ox; wire [9:0] oy; wire locked;
    nes_video dut (
        .dim(1'b1), .hide_os(hide), .fb_en(1'b0), .fb_a(16'd0), .fb_we(1'b0), .fb_wd(6'd0), .fb_q(),   // save-state ports unused here
        .clk(clk), .resetn(resetn), .color(color), .cycle(cycle), .scanline(scanline),
        .aspect(aspect == 1), .wide(aspect == 2), .smooth(smooth), .pause_req(1'b0), .nes_pause(nes_pause), .nes_held(nes_pause && div == 2),
        .overlay(1'b0), .overlay_x(ox), .overlay_y(oy), .overlay_color(16'h0),
        .pclk(pclk), .sclk(sclk), .plock(plock), .locked_led(locked), .dbg_clk(1'b0), .dbg_addr(8'h0), .dbg_data(),
        .tmds_clk_n(), .tmds_clk_p(), .tmds_d_n(), .tmds_d_p());

    integer f = 0, frame = 0, lines = 0, npx = 0;
    string out;
    reg vs_q = 0;
    initial begin
        if (!$value$plusargs("aspect=%d", aspect)) aspect = 0;
        if (!$value$plusargs("smooth=%d", smooth)) smooth = 1;
        if (!$value$plusargs("hide=%d", hide)) hide = 0;
        if (!$value$plusargs("out=%s", out)) out = "frame.ppm";
        #1000 plock = 1;
        #5000 resetn = 1;
    end
    localparam CAPTURE = 5;
    always @(posedge pclk) begin
        vs_q <= dut.vs3;
        if (dut.hc == 0) lines <= lines + 1;
        if (dut.vs3 && !vs_q) begin
            $display("vsync %0d: %0d lines since previous, genlocked=%0d, %0d px captured",
                     frame, lines, locked, npx);
            lines <= 0;
            frame <= frame + 1;
            if (frame + 1 == CAPTURE) begin
                f = $fopen(out, "w");
                $fwrite(f, "P3\n1024 600\n255\n");
            end
            if (frame + 1 == CAPTURE + 1) begin
                $fclose(f);
                $finish;
            end
        end
        if (frame == CAPTURE && dut.de3) begin
            $fwrite(f, "%0d %0d %0d\n", dut.rgb3[23:16], dut.rgb3[15:8], dut.rgb3[7:0]);
            npx <= npx + 1;
        end
    end
endmodule

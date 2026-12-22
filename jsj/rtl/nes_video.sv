// NES video to DVI at 1024x600 for the tangLoaderNES rig. Replaces
// nand2mario's src/nes2hdmi.sv (720p HDMI with audio); audio goes to the
// I2S amplifier instead (nes_audio_i2s.v).
//
// Clocks: clk = NES clock (writes the frame buffer), pclk = 57.6 MHz pixel
// clock, sclk = 5x pclk for the serialisers.
//
// Timing: 1024x600 active, H total 1498 (FP 160, sync 136, BP 178),
// V total 640 lines, fixed 60.080107 Hz. VS edges align to the HS leading
// edge at (1184,602)/(1184,608). This is about 0.027% slower than the previous
// 1536x624 signal; no PLL frequency changes.
//
// Frame lock by holding the NES: the output frame spans exactly 359520
// machine clocks at 21.6 MHz. A rendered NTSC NES frame alternates 357368 /
// 357364 clocks (89342 / 89341 PPU dots). The NES is held in two ways:
// - every scanline: LINE_HOLD (7) actual frozen clocks, 262*7 = 1834/frame;
// - near the end of scanline LOCK_SL-1: the remaining 318/322 clocks until
//   the screen reaches REL_LINE (638), also absorbing phase drift.
// Distributing most of the hold across scanlines avoids a large audio
// discontinuity once per frame. The small overall rate change follows the
// fixed display refresh, as in the previous implementation.
// The source is released two output lines before line 0. Rows 0..3 are
// already captured; the reader never catches the writer during steady
// running. jsj/sim/run_genlock.sh checks actual framebuffer-read generations
// including both blend rows, plus pause recovery and odd-frame shortening.
// Why not genlock by varying the frame length: the frames then alternate 620
// and 621 lines, and the test monitor re-synced (a blank) a few seconds after
// every game start until it accepted that.
//
// Pause (in-game menu): pause_req keeps the NES held at the same point; the
// screen timing never changes, and on release the NES leaves at REL_LINE as
// in every frame. At game start (ROM loading, NES in reset) the screen runs
// on; the first hold puts the NES in step within one frame.
//
// Scaling: 240 NES rows -> 600 lines (2.5x). With smooth=1 each pair of
// rows A,B becomes A A (A+B)/2 B B (area sampling: every output line shows
// exactly the source area it covers). With smooth=0, nearest row: 3 2 3 2.
// Columns: aspect=0 gives the NES's 8:7 pixel aspect (7 pixels -> 20,
// 732 wide), aspect=1 fills 4:3 (8 pixels -> 25, 800 wide), wide=1
// stretches to the full 1024 (1 pixel -> 4, no blending needed). Same
// area/nearest choice horizontally. The picture is centred.
//
// Pipeline: a line buffer (two banks by column parity, double-buffered by
// line) is filled during the previous line with the palette-converted,
// vertically blended row, so the horizontal scaler reads the current and
// next NES pixel in one clock.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3. The frame-buffer write logic
// and palette come from nand2mario's nes2hdmi.sv (GPLv3).

module nes_video #(
    parameter LINE_HOLD = 7     // frozen clocks per NES scanline (0: none)
) (
`ifdef TL_HDMI_AUDIO
    input wire [15:0] hdmi_pcm,
    input wire hdmi_toggle,
    input wire hdmi_enable, speaker_dvi,
`endif
    input clk,              // NES clock
    input resetn,           // clk domain

    // NES video
    input [5:0] color,
    input [8:0] cycle,
    input [8:0] scanline,
    // frame buffer access for save-state previews (clk domain, tl_nes_ss):
    // while fb_en the buffer's clk-side port is fb_a/fb_we/fb_wd, and fb_q
    // is the pixel at fb_a one clock later (the NES is paused then)
    input        fb_en,
    input [15:0] fb_a,
    input        fb_we,
    input [5:0]  fb_wd,
    output reg [5:0] fb_q = 0,

    // settings (pclk domain, static or slow)
    input aspect,           // 0: 8:7 pixel aspect, 1: 4:3
    input wide,             // 1: stretch to 1024 wide (overrides aspect)
    input smooth,           // 1: area-blended scaling, 0: nearest
    input hide_os,          // 1: 8 NES pixels black on all four sides, as a CRT hid them (overscan; pclk)

    // pause (clk domain)
    input pause_req,
    output nes_pause,       // to nes.v pause
    input nes_held,         // nes.v ss_ready: the NES is frozen this clock

    // overlay (iosys menu)
    input overlay,
    input dim,              // dim the picture under the overlay (pclk)
    output [10:0] overlay_x,
    output [9:0] overlay_y,
    input [15:0] overlay_color,     // BGR5, [15] opacity; valid 2 pclk after overlay_x/y

    input pclk,
    input sclk,
    input plock,            // qualified pixel-domain readiness (raw lock in legacy callers)

    output locked_led,      // high while the NES is held in step with the screen

    // debug: frame event log (dbg_clk domain)
    input        dbg_clk,
    input  [7:0] dbg_addr,  // entry addr[7:2], byte addr[1:0]
    output reg [7:0] dbg_data,

    output       tmds_clk_n,
    output       tmds_clk_p,
    output [2:0] tmds_d_n,
    output [2:0] tmds_d_p
);
    // 2C02 palette, copied from nand2mario's src/nes2hdmi.sv (nesdev wiki PPU palettes).
    function automatic [23:0] nes_palette(input [5:0] i);
        case (i)
        6'd0: nes_palette = 24'h545454;
        6'd1: nes_palette = 24'h001e74;
        6'd2: nes_palette = 24'h081090;
        6'd3: nes_palette = 24'h300088;
        6'd4: nes_palette = 24'h440064;
        6'd5: nes_palette = 24'h5c0030;
        6'd6: nes_palette = 24'h540400;
        6'd7: nes_palette = 24'h3c1800;
        6'd8: nes_palette = 24'h202a00;
        6'd9: nes_palette = 24'h083a00;
        6'd10: nes_palette = 24'h004000;
        6'd11: nes_palette = 24'h003c00;
        6'd12: nes_palette = 24'h00323c;
        6'd13: nes_palette = 24'h000000;
        6'd14: nes_palette = 24'h000000;
        6'd15: nes_palette = 24'h000000;
        6'd16: nes_palette = 24'h989698;
        6'd17: nes_palette = 24'h084cc4;
        6'd18: nes_palette = 24'h3032ec;
        6'd19: nes_palette = 24'h5c1ee4;
        6'd20: nes_palette = 24'h8814b0;
        6'd21: nes_palette = 24'ha01464;
        6'd22: nes_palette = 24'h982220;
        6'd23: nes_palette = 24'h783c00;
        6'd24: nes_palette = 24'h545a00;
        6'd25: nes_palette = 24'h287200;
        6'd26: nes_palette = 24'h087c00;
        6'd27: nes_palette = 24'h007628;
        6'd28: nes_palette = 24'h006678;
        6'd29: nes_palette = 24'h000000;
        6'd30: nes_palette = 24'h000000;
        6'd31: nes_palette = 24'h000000;
        6'd32: nes_palette = 24'heceeec;
        6'd33: nes_palette = 24'h4c9aec;
        6'd34: nes_palette = 24'h787cec;
        6'd35: nes_palette = 24'hb062ec;
        6'd36: nes_palette = 24'he454ec;
        6'd37: nes_palette = 24'hec58b4;
        6'd38: nes_palette = 24'hec6a64;
        6'd39: nes_palette = 24'hd48820;
        6'd40: nes_palette = 24'ha0aa00;
        6'd41: nes_palette = 24'h74c400;
        6'd42: nes_palette = 24'h4cd020;
        6'd43: nes_palette = 24'h38cc6c;
        6'd44: nes_palette = 24'h38b4cc;
        6'd45: nes_palette = 24'h3c3c3c;
        6'd46: nes_palette = 24'h000000;
        6'd47: nes_palette = 24'h000000;
        6'd48: nes_palette = 24'heceeec;
        6'd49: nes_palette = 24'ha8ccec;
        6'd50: nes_palette = 24'hbcbcec;
        6'd51: nes_palette = 24'hd4b2ec;
        6'd52: nes_palette = 24'hecaeec;
        6'd53: nes_palette = 24'hecaed4;
        6'd54: nes_palette = 24'hecb4b0;
        6'd55: nes_palette = 24'he4c490;
        6'd56: nes_palette = 24'hccd278;
        6'd57: nes_palette = 24'hb4de78;
        6'd58: nes_palette = 24'ha8e290;
        6'd59: nes_palette = 24'h98e2b4;
        6'd60: nes_palette = 24'ha0d6e4;
        6'd61: nes_palette = 24'ha0a2a0;
        6'd62: nes_palette = 24'h000000;
        6'd63: nes_palette = 24'h000000;
        endcase
    endfunction

    localparam H_ACT = 1024, H_FP = 160, H_SYNC = 136, H_TOT = 1498;
    localparam V_ACT = 600,  V_FP = 3,   V_SYNC = 6,   V_MAX = 640;
    localparam REL_LINE = V_MAX - 2;    // the NES is let go here; line 0 follows two lines later
    localparam LOCK_SL = 4;             // the NES is held at the end of scanline LOCK_SL-1

    // ------------------------------------------------------------------
    // Frame buffer: 256x240 palette indices, written in the NES domain
    // (from nes2hdmi.sv), read in the pixel domain.
    // ------------------------------------------------------------------
    logic [5:0]  mem [0:256*240-1];
    logic [15:0] wa;
    logic [5:0]  wd;
    logic        we;
    logic [15:0] ra;
    logic [5:0]  rd;
    wire [15:0] wa_m = fb_en ? fb_a : wa;
    always_ff @(posedge clk)   // (Gowin DPB: normal write mode, so read only when not writing)
        if (fb_en ? fb_we : we) mem[wa_m] <= fb_en ? fb_wd : wd;
        else fb_q <= mem[wa_m];
    always_ff @(posedge pclk) rd <= mem[ra];

    logic       initializing = 1;
    logic [7:0] init_x = 0, init_y = 0;
    logic [8:0] r_scanline, r_cycle;
    always_ff @(posedge clk) begin
        if (~resetn) begin
            initializing <= 1;
            init_x <= 0; init_y <= 0;
            we <= 0;
        end else if (initializing) begin  // clear to palette 0 (grey)
            init_x <= init_x + 1'd1;
            init_y <= init_x == 255 ? init_y + 1'd1 : init_y;
            if (init_y == 240) initializing <= 0;
            we <= 1;
            wa <= {init_y, init_x};
            wd <= 0;
        end else begin
            r_scanline <= scanline;
            r_cycle <= cycle;
            we <= 1'b0;
            if ((r_scanline != scanline || r_cycle != cycle) && scanline < 9'd240 && ~cycle[8]) begin
                wa <= {scanline[7:0], cycle[7:0]};
                wd <= color;
                we <= 1'b1;
            end
        end
    end

    // hold handshake: clk holds the NES at the end of scanline LOCK_SL-1
    // (once per pass); pclk toggles rel_t at line REL_LINE to let it go,
    // unless the in-game menu wants it paused
    logic       rel_t = 0;              // pclk
    logic [2:0] rel_s = 0;
    logic       armed = 1;
    logic       fhold = 0;              // the frame hold (the handshake with pclk)
    always_ff @(posedge clk or negedge resetn) begin
      if (!resetn) begin rel_s <= 0; armed <= 1; fhold <= 0; end
      else begin
        rel_s <= {rel_s[1:0], rel_t};
        if (scanline != LOCK_SL - 1) armed <= 1;
        if (!fhold) begin
            if (armed && !initializing && scanline == LOCK_SL - 1 && cycle >= 9'd300)
                fhold <= 1;
        end else if (!pause_req && rel_s[2] != rel_s[1]) begin
            fhold <= 0;
            armed <= 0;
        end
      end
    end

    // scanline hold: LINE_HOLD frozen clocks at the start of every scanline
    logic [8:0] ls_line = 0;
    logic [3:0] ls_cnt = 0;
    logic       lhold = 0;
    always_ff @(posedge clk or negedge resetn) begin
      if (!resetn) begin ls_line <= 0; ls_cnt <= 0; lhold <= 0; end
      else begin
        ls_line <= scanline;
        if (LINE_HOLD != 0 && ls_line != scanline && !initializing) begin
            lhold <= 1; ls_cnt <= 4'(LINE_HOLD);
        end else if (lhold && nes_held) begin
            ls_cnt <= ls_cnt - 1'd1;
            if (ls_cnt == 4'd1) lhold <= 0;
        end
      end
    end
    assign nes_pause = fhold | lhold;

    // ------------------------------------------------------------------
    // Timing generator (pclk): fixed 640-line frames
    // ------------------------------------------------------------------
    logic [3:0] prst = 4'hf;
    always_ff @(posedge pclk or negedge plock)
        if (!plock) prst <= 4'hf;
        else        prst <= {prst[2:0], 1'b0};
    wire rst = prst[3];

    logic [10:0] hc = 0;
    logic [9:0]  vc = 0;
    logic [7:0]  lock_hold = 8'hff;     // frames since the NES was last released in step
    logic        rel_now = 0;           // released during this frame
    logic [1:0]  hold_s = 0, req_s = 0;
    wire line_end = hc == H_TOT - 1;
    wire paused = hold_s[1];

    always_ff @(posedge pclk or posedge rst) begin
        if (rst) begin
            hc <= 0; vc <= 0; lock_hold <= 8'hff; rel_now <= 0;
            hold_s <= 0; req_s <= 0; rel_t <= 0;
        end else begin
            hold_s <= {hold_s[0], fhold};
            req_s <= {req_s[0], pause_req};
            if (paused && !req_s[1] && hc == 0 && vc == REL_LINE) begin rel_t <= ~rel_t; rel_now <= 1; end
            hc <= line_end ? 11'd0 : hc + 1'd1;
            if (line_end) begin
                if (vc == V_MAX - 1) begin
                    vc <= 0;
                    rel_now <= 0;
                    lock_hold <= rel_now ? 8'd0 : lock_hold == 8'hff ? lock_hold : lock_hold + 1'd1;
                end else
                    vc <= vc + 1'd1;
            end
        end
    end
    assign locked_led = lock_hold < 8'd2;

`ifdef JSJ_FRAME_LOG
    // frame event log (64 entries, kept until full): a frame is logged when
    // its flags change. Entry: [15:0] frame number since configuration,
    // [25:16] lines, [26] NES released in step this frame, [28] NES held at the
    // frame's end, [31] menu pause requested.
    logic [31:0] flog [0:63];
    logic [5:0]  flog_n = 0;
    logic        flog_full = 0;
    logic [15:0] fcnt = 0;
    logic [9:0]  flen = 0;
    logic [5:0]  fsig_prev = 6'h3F;
    always_ff @(posedge pclk) begin
        if (line_end && !rst) begin
            flen <= flen + 1'd1;
            if (vc == V_MAX - 1) begin
                logic [5:0] sig;
                logic [9:0] len;
                sig = {req_s[1], 2'b00, paused, 1'b0, rel_now};
                len = flen + 1'd1;
                if (!flog_full && (sig != fsig_prev || len != V_MAX)) begin
                    flog[flog_n] <= {sig, len, fcnt};
                    flog_n <= flog_n + 1'd1;
                    if (&flog_n) flog_full <= 1;
                end
                fsig_prev <= sig;
                fcnt <= fcnt + 1'd1;
                flen <= 0;
            end
        end
    end
    logic [31:0] flog_q;
    always_ff @(posedge dbg_clk) begin
        flog_q <= flog[dbg_addr[7:2]];
        dbg_data <= flog_q[{dbg_addr[1:0], 3'b000} +: 8];
    end
`else
    // (frame event log: a genlock debug aid, built only with JSJ_FRAME_LOG)
    always_ff @(posedge dbg_clk) dbg_data <= 8'h00;
`endif

    // ------------------------------------------------------------------
    // Line preparation: during line L-1 (or the pre-line), fill the line
    // buffer for line L with RGB of NES row a, or the average of rows a,b.
    // ------------------------------------------------------------------
    // vertical position of the line being prepared, in 1/5 NES rows
    logic [7:0] vrow;
    logic [2:0] vph;
    wire prep_line = vc == V_MAX - 1 || vc < V_ACT - 1;
    wire [9:0] prep_target = vc == V_MAX - 1 ? 10'd0 : vc + 1'd1;
    wire       vblend = vph == 3'd4;                     // straddles rows vrow, vrow+1
    logic [7:0] row_a, row_b;
    logic       pblend, pbuf;
    // overscan: the 8-pixel border a CRT hid on every side. Games park things
    // there (Punch-Out's MMC2 latch sprite at the top; SMB3's scroll seam and
    // left-column mask at the sides). Blanked, never cropped: the scaling and
    // the picture's place stay the same.
    wire os_a = hide_os && (row_a < 8'd8 || row_a >= 8'd232);
    wire os_b = hide_os && (row_b < 8'd8 || row_b >= 8'd232);
    wire os_c = hide_os && (col_d2 < 8'd8 || col_d2 >= 8'd248);

    logic [8:0] pcol;          // column being requested, 256 = done
    logic       pphase;        // 0: request row a, 1: request row b
    logic [7:0] col_d1, col_d2;
    logic       ph_d1, ph_d2, val_d1, val_d2;
    logic [23:0] rgb_a;

    // line buffer: [buf][col>>1], even and odd banks
    logic [23:0] lbE [0:255];
    logic [23:0] lbO [0:255];
    logic        lb_we;
    logic [7:0]  lb_wa;
    logic        lb_wodd;
    logic [23:0] lb_wd;
    logic [7:0]  lb_raE, lb_raO;
    logic [23:0] lb_rdE, lb_rdO;
    always_ff @(posedge pclk) begin
        if (lb_we && !lb_wodd) lbE[lb_wa] <= lb_wd;
        if (lb_we &&  lb_wodd) lbO[lb_wa] <= lb_wd;
        lb_rdE <= lbE[lb_raE];
        lb_rdO <= lbO[lb_raO];
    end

    function automatic [23:0] avg24(input [23:0] p, input [23:0] q);
        logic [8:0] r, g, b;
        r = p[23:16] + q[23:16];
        g = p[15:8]  + q[15:8];
        b = p[7:0]   + q[7:0];
        avg24 = {r[8:1], g[8:1], b[8:1]};
    endfunction

    always_ff @(posedge pclk) begin
        lb_we <= 0;
        if (rst) begin
            pcol <= 9'd256; val_d1 <= 0; val_d2 <= 0;
            vrow <= 0; vph <= 0;
        end else begin
            // start of a preparation line: choose rows, advance the vertical position
            if (hc == 0 && prep_line) begin
                logic [7:0] r0; logic [2:0] p0;
                if (prep_target == 0) begin r0 = 0; p0 = 0; end
                else begin r0 = vrow; p0 = vph; end
                if (smooth) begin
                    row_a <= r0;
                    row_b <= (p0 == 3'd4) ? r0 + 1'd1 : r0;
                    pblend <= p0 == 3'd4;
                end else begin
                    row_a <= (p0 == 3'd4) ? r0 + 1'd1 : r0;   // centre of the line
                    row_b <= (p0 == 3'd4) ? r0 + 1'd1 : r0;
                    pblend <= 0;
                end
                pbuf <= prep_target[0];
                // position of the following line
                if (p0 + 3'd2 >= 3'd5) begin vrow <= r0 + 1'd1; vph <= p0 + 3'd2 - 3'd5; end
                else                   begin vrow <= r0;        vph <= p0 + 3'd2;        end
                pcol <= 0; pphase <= 0;
            end else if (!pcol[8]) begin
                pphase <= ~pphase;
                if (pphase) pcol <= pcol + 1'd1;
            end

            // stage 0: address; stage 1: row a index back; stage 2: row b index back
            ra <= {pphase ? row_b : row_a, pcol[7:0]};
            val_d1 <= !pcol[8] && !(hc == 0 && prep_line);
            ph_d1  <= pphase;
            col_d1 <= pcol[7:0];
            val_d2 <= val_d1; ph_d2 <= ph_d1; col_d2 <= col_d1;
            if (val_d2 && !ph_d2)
                rgb_a <= os_a || os_c ? 24'h0 : nes_palette(rd);
            if (val_d2 && ph_d2) begin
                lb_we   <= 1;
                lb_wodd <= col_d2[0];
                lb_wa   <= {pbuf, col_d2[7:1]};
                lb_wd   <= pblend ? avg24(rgb_a, os_b || os_c ? 24'h0 : nes_palette(rd)) : rgb_a;
            end
        end
    end
    // ra -> rd is one pclk; with ra registered the index is back two clocks
    // after the request (stage d2). rgb_a/row b pair up on the same column.

    // ------------------------------------------------------------------
    // Horizontal scaler, display side (stage 0 = hc/vc)
    // ------------------------------------------------------------------
    wire [10:0] W   = wide ? 11'd1024 : aspect ? 11'd800 : 11'd732;
    wire [10:0] X0  = wide ? 11'd0    : aspect ? 11'd112 : 11'd146;
    wire [4:0]  D   = wide ? 5'd4     : aspect ? 5'd25 : 5'd20;
    wire [3:0]  STP = wide ? 4'd1     : aspect ? 4'd8  : 4'd7;

    logic [8:0] src;
    logic [4:0] acc;
    wire in_win0 = hc >= X0 && hc < X0 + W && vc < V_ACT;

    // weight of the current pixel, 0..256, for an output pixel starting at acc
    function automatic [8:0] w_cur(input asp, input sm, input [4:0] a);
        logic [5:0] d, e;
        d = asp ? 6'd25 : 6'd20;
        e = {1'b0, a} + (asp ? 6'd8 : 6'd7);
        if (e <= d)     w_cur = 9'd256;                  // inside one NES pixel
        else if (!sm)   w_cur = (2 * a + (asp ? 8 : 7) < 2 * d) ? 9'd256 : 9'd0;
        else if (!asp)
            case (a)
            5'd14: w_cur = 219; 5'd15: w_cur = 183; 5'd16: w_cur = 146;
            5'd17: w_cur = 110; 5'd18: w_cur = 73;  default: w_cur = 37;
            endcase
        else
            case (a)
            5'd18: w_cur = 224; 5'd19: w_cur = 192; 5'd20: w_cur = 160;
            5'd21: w_cur = 128; 5'd22: w_cur = 96;  5'd23: w_cur = 64;
            default: w_cur = 32;
            endcase
    endfunction

    // stage 0 -> 1 registers
    wire  [5:0] acc_n = {1'b0, acc} + STP;
    logic       win1, odd1, cur_ok1, nxt_ok1;
    logic [8:0] w1;
    always_ff @(posedge pclk) begin
        if (!in_win0) begin
            src <= 0; acc <= 0;
        end else if (acc_n >= D) begin
            src <= src + 1'd1; acc <= acc_n - D;
        end else
            acc <= acc_n[4:0];
        // the data for pixel hc is read at hc-1: at a line's last clock use
        // the next line's bank (matters only when the window starts at 0)
        lb_raE <= {vc[0] ^ line_end, src[7:1] + src[0]};     // even pixel: src or src+1
        lb_raO <= {vc[0] ^ line_end, src[7:1]};              // odd pixel
        win1    <= in_win0;
        odd1    <= src[0];
        cur_ok1 <= src < 9'd256;
        nxt_ok1 <= src < 9'd255;
        w1      <= wide ? 9'd256 : w_cur(aspect, smooth, acc);   // 4x: never straddles
    end
    // src even: cur = E[src/2], nxt = O[src/2]
    // src odd:  cur = O[src/2], nxt = E[src/2 + 1]   (lb_raE adds src[0])

    // stage 1 -> 2: data back from the line buffer; pick and mix
    logic        win2;
    logic [23:0] cur2, nxt2;
    logic [8:0]  w2;
    always_ff @(posedge pclk) begin
        win2 <= win1;
        w2   <= w1;
        cur2 <= !cur_ok1 ? 24'h0 : (odd1 ? lb_rdO : lb_rdE);
        nxt2 <= !nxt_ok1 ? 24'h0 : (odd1 ? lb_rdE : lb_rdO);
    end
    function automatic [7:0] mix8(input [7:0] c, input [7:0] n, input [8:0] w);
        logic [16:0] m;
        m = c * w + n * (9'd256 - w);
        mix8 = m[15:8] | {8{m[16]}};
    endfunction

    // stage 2 -> 3: mixed pixel, overlay, syncs
    logic [23:0] rgb3;
    logic de1, hs1, vs1, de2, hs2, vs2, de3, hs3, vs3;
    always_ff @(posedge pclk) begin
        logic [23:0] p;
        p = win2 ? {mix8(cur2[23:16], nxt2[23:16], w2),
                    mix8(cur2[15:8],  nxt2[15:8],  w2),
                    mix8(cur2[7:0],   nxt2[7:0],   w2)} : 24'h0;
        if (overlay) begin
            if (dim) p = {2'b0, p[23:18], 2'b0, p[15:10], 2'b0, p[7:2]};    // dim under the menu
            if (overlay_color[15])
                p = {overlay_color[4:0], 3'b0, overlay_color[9:5], 3'b0, overlay_color[14:10], 3'b0};
        end
        rgb3 <= p;
    end
    wire de_s0 = hc < H_ACT && vc < V_ACT;
    wire hs_s0 = !(hc >= H_ACT + H_FP && hc < H_ACT + H_FP + H_SYNC);  // H-
    wire vs_s0 = ((vc > V_ACT + V_FP - 1 || (vc == V_ACT + V_FP - 1 && hc >= H_ACT + H_FP)) &&
                  (vc < V_ACT + V_FP + V_SYNC - 1 || (vc == V_ACT + V_FP + V_SYNC - 1 && hc < H_ACT + H_FP))); // V+, aligned to H leading edge
    always_ff @(posedge pclk) begin
        de1 <= de_s0; hs1 <= hs_s0; vs1 <= vs_s0;
        de2 <= de1;   hs2 <= hs1;   vs2 <= vs1;
        de3 <= de2;   hs3 <= hs2;   vs3 <= vs2;
    end

    assign overlay_x = hc;
    assign overlay_y = vc;

`ifdef TL_HDMI_AUDIO
    // Align coordinates with the three-stage pixel pipeline.
    logic [10:0] x1,x2,x3;
    logic [9:0] y1,y2,y3;
    logic [2:0] audio_sync = 0;
    logic sample_tick = 0;
    logic [15:0] pcm = 0;
    always_ff @(posedge pclk) begin
        x1 <= hc; x2 <= x1; x3 <= x2;
        y1 <= vc; y2 <= y1; y3 <= y2;
        audio_sync <= {audio_sync[1:0], hdmi_toggle};
        sample_tick <= audio_sync[2] ^ audio_sync[1];
        if (audio_sync[2] != audio_sync[1]) pcm <= hdmi_pcm;
    end
    gw_hdmi_tx #(.H_ACTIVE(H_ACT), .H_TOTAL(H_TOT), .V_ACTIVE(V_ACT),
        .V_TOTAL(V_MAX), .PIXEL_HZ(57600000.0)) dvi (
        .pclk(pclk), .sclk(sclk), .rst(rst), .de(de3), .hs(hs3), .vs(vs3),
        .speaker_dvi(speaker_dvi), .hdmi_enable(hdmi_enable), .x(x3), .y({1'b0,y3}), .rgb(rgb3), .sample_tick(sample_tick),
        .pcm_left(pcm), .pcm_right(pcm),
`else
    gw_dvi_tx dvi (
        .pclk(pclk), .sclk(sclk), .rst(rst),
        .de(de3), .hs(hs3), .vs(vs3),
        .r(rgb3[23:16]), .g(rgb3[15:8]), .b(rgb3[7:0]),
`endif
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );
endmodule

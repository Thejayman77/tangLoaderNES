// tl_nes_ss: NES save states for the tangLoader platform (docs/STATES.md in
// tangLoader). The S3 pauses the console (in-game menu), opens a session,
// and moves the state through the shell's core register port:
//
//   - the state chain: every NES state register on one shift chain
//     (src/*: ss_en/ss_i/ss_o), moved in one unbroken burst of SS_BITS
//     clocks (between bursts parts of the console still clock, so the chain
//     must never stop half way) to or from a 256-byte buffer the S3 reads
//     and writes at leisure. "Save" rotates the chain (it closes on itself,
//     so the console is left as it was) copying every bit to the buffer;
//     "load" shifts the buffer in. Bit k of the stream is buffer byte k/8,
//     bit k%8; bit 0 is the first to leave. The chain starts here: SIG (16 bits, put back to
//     SIG_VALUE whenever the chain is still), then the two SDRAM read
//     latches (see below), then the board top's joypad registers, then the
//     NES. Status bit 2 says SIG holds SIG_VALUE: after a full read or a
//     full load it proves the chain length matched.
//   - the PPU's internal RAMs (OAM, sprite temp, palette) and the MMC5's
//     1 KB expansion RAM through the NES ss_m* port;
//   - SDRAM (CPU RAM, VRAM, CHR RAM, cartridge RAM) through port B of
//     sdram_nes: reads through a register window, writes through the window
//     or the shell's byte stream (stream addr[22:21] = 2'b11: SDRAM address
//     {1'b1, addr[20:0]}). Writes to the cartridge RAM also go to the
//     battery-save mirror (sv_*).
//   - the screen's frame buffer (nes_video, 256x240 palette indices) for the
//     slot previews: read through a register window, written through the
//     stream (addr[22:20] = 3'b101: pixel addr[15:0] = {row, column}).
//
// While a session is open the NES's own SDRAM requests are held off, its
// video and audio outputs are frozen by the top (busy), and at the end the
// SDRAM controller's read latches are put back (from the chain) and its
// request edge detectors resynchronised (sd_sync), so the console resumes
// exactly where the state says.
//
// Core registers (fclk, shell port):
//   0xD00 W [0] session open.  R [0] session engaged (NES held, port B ours)
//                                [1] game's mapper supports states
//                                [2] SIG == SIG_VALUE   [3] NES paused at a cycle boundary
//                                [4] stream overrun (a byte was lost; load failed)
//   0xD01/0xD02 R chain length in bits (lo, hi)
//   0xD03 R format version
//   0xD04-0xD06 W SDRAM window base [7:0] [15:8] [21:16]
//   0xD08 W 1: save (chain -> buffer), 2: load (buffer -> chain); answers when done
//   0xD09 W frame buffer row for the 0x4000 window (0-239; the window is two rows)
//   0x1000-0x10FF chain buffer
//   0x4000-0x41FF frame buffer rows N, N+1 (palette index per pixel), for previews
//   0x1400-0x153F PPU RAM: 0-255 OAM, 256-287 sprite temp, 288-319 palette
//   0x1800-0x1BFF MMC5 expansion RAM (version 2)
//   0x2000-0x3FFF SDRAM base + (address - 0x2000)
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module tl_nes_ss #(
    parameter [15:0] SS_BITS = 16'd0,     // whole chain, set from the sim (jsj/sim_ss)
    parameter [7:0]  VERSION = 8'd2      // 2: all licensed North American mappers, MMC5 ExRAM
) (
    // shell register port (fclk)
    input             fclk,
    input             creg_req,
    input             creg_we,
    input      [15:0] creg_addr,
    input       [7:0] creg_wdata,
    output reg        creg_ack = 0,
    output reg  [7:0] creg_rdata = 0,

    // NES clock domain
    input             clk,
    input             stream_stb,      // shell byte stream (tl_stream_cdc), clk domain
    input      [23:0] stream_addr,
    input       [7:0] stream_data,
    output reg        busy = 0,        // session on: hold video/audio/pads still (a little longer than sd_sel)
    // chain
    output            ss_en,
    output            ss_top_i,        // into the top's own segment (joypads)...
    input             ss_top_o,        // ...which then feeds the NES ss_i
    input             ss_o,            // from the NES
    input             nes_ready,       // NES ss_ready
    input             nes_ok,          // NES ss_ok
    // PPU RAM port
    output            ss_mem,
    output reg [10:0] ss_ma = 0,       // [10]: MMC5 expansion RAM
    output reg        ss_mwe = 0,
    output reg  [7:0] ss_md = 0,
    input       [7:0] ss_mq,
    // SDRAM port B while busy
    output            sd_sel,          // port B: ours (engaged) or the NES's
    output reg [21:0] sd_addr = 0,
    output reg        sd_oe = 0,
    output reg        sd_we = 0,
    output reg  [7:0] sd_din = 0,
    input       [7:0] sd_doutA,        // sdram_nes doutA / doutB (live)
    input       [7:0] sd_doutB,
    output reg        sd_sync = 0,     // put back the read latches, resync request edges
    output reg  [7:0] sd_forceA = 0,
    output reg  [7:0] sd_forceB = 0,
    // battery-save mirror writes (cartridge RAM 0x3C0000-0x3C1FFF)
    output reg        sv_we = 0,
    output reg [12:0] sv_wa = 0,
    output reg  [7:0] sv_wd = 0,
    // frame buffer port (nes_video fb_*)
    output            fb_en,
    output reg [15:0] fb_a = 0,
    output reg        fb_we = 0,
    output reg  [5:0] fb_wd = 0,
    input       [5:0] fb_q
);
    localparam [15:0] SIG_VALUE = 16'hC35A;

    // ---------------- fclk side: registers and requests ----------------
    reg        session = 0;
    reg [21:0] base = 0;
    reg        req_t = 0;              // toggles per operation for the clk side
    reg  [3:0] op = 0;                 // 0/1 buffer rd/wr, 2/3 PPU RAM, 4/5 SDRAM, 6 save, 7 load, 8/9 frame buffer
    reg  [7:0] fb_row = 0;
    reg [21:0] op_addr = 0;
    reg  [7:0] op_data = 0;
    reg        waiting = 0;
    reg  [2:0] done_s = 0;
    reg        done_t = 0;             // clk side
    reg  [7:0] result = 0;             // clk side, stable when done_t toggles
    reg  [4:0] st_c = 0;               // clk-side status, synchronised below
    reg  [4:0] st_s0 = 0, st_f = 0;

    wire in_ctl   = creg_addr[15:4] == 12'h0D0;
    wire in_chain = creg_addr[15:8] == 8'h10;                    // 0x1000-0x10FF
    wire in_cmd   = in_ctl && creg_addr[3:0] == 4'h8 && creg_we;  // 0xD08
    wire in_ppu   = creg_addr[15:9] == 7'b0001_010 && creg_addr[8:0] < 9'd320; // 0x1400-0x153F
    wire in_ex    = creg_addr[15:10] == 6'b0001_10;              // 0x1800-0x1BFF
    wire in_sd    = creg_addr[15:13] == 3'b001;                  // 0x2000-0x3FFF
    wire in_fb    = creg_addr[15:9] == 7'b0100_000;              // 0x4000-0x41FF
    wire [8:0] ppu_a = creg_addr[8:0] - 9'h000;                  // 0x1400 + n: n in [8:0] (0x1400 & 0x1FF = 0)

    always @(posedge fclk) begin
        creg_ack <= 0;
        done_s <= {done_s[1:0], done_t};
        st_s0 <= st_c; st_f <= st_s0;
        if (creg_req && in_cmd && st_f[0] && (creg_wdata == 8'd1 || creg_wdata == 8'd2)) begin
            op <= creg_wdata == 8'd1 ? 4'd6 : 4'd7;
            req_t <= ~req_t;
            waiting <= 1;
        end else if (creg_req && in_ctl) begin
            creg_ack <= 1;
            if (creg_we) case (creg_addr[3:0])
                4'h0: session <= creg_wdata[0];
                4'h4: base[7:0] <= creg_wdata;
                4'h5: base[15:8] <= creg_wdata;
                4'h6: base[21:16] <= creg_wdata[5:0];
                4'h9: fb_row <= creg_wdata;
                default: ;
            endcase
            else case (creg_addr[3:0])
                4'h0: creg_rdata <= {3'h0, st_f};
                4'h1: creg_rdata <= SS_BITS[7:0];
                4'h2: creg_rdata <= SS_BITS[15:8];
                4'h3: creg_rdata <= VERSION;
                4'h4: creg_rdata <= base[7:0];
                4'h5: creg_rdata <= base[15:8];
                4'h6: creg_rdata <= {2'b00, base[21:16]};
                default: creg_rdata <= 8'h00;
            endcase
        end else if (creg_req && (in_chain || in_ppu || in_ex || in_sd || in_fb)) begin
            // not engaged: answer at once (reads 0) so the shell never waits
            if (!st_f[0]) begin creg_ack <= 1; creg_rdata <= 8'h00; end
            else begin
                op <= in_chain ? (creg_we ? 4'd1 : 4'd0) :   // buffer read / write
                      (in_ppu || in_ex) ? (creg_we ? 4'd3 : 4'd2) :
                      in_fb    ? (creg_we ? 4'd9 : 4'd8) :
                                 (creg_we ? 4'd5 : 4'd4);
                op_addr <= in_ppu ? {13'd0, ppu_a} : in_ex ? {11'd0, 1'b1, creg_addr[9:0]} : in_chain ? {14'd0, creg_addr[7:0]} :
                           in_fb ? {6'd0, fb_row, 8'h00} + {13'd0, creg_addr[8:0]} : base + {9'd0, creg_addr[12:0]};
                op_data <= creg_wdata;
                req_t <= ~req_t;
                waiting <= 1;
            end
        end
        if (waiting && done_s[2] != done_s[1]) begin
            waiting <= 0;
            creg_ack <= 1;
            creg_rdata <= result;
        end
    end

    // ---------------- clk side: the session and the operations ----------------
    reg [2:0]  sess_s = 0, req_s = 0;
    reg [15:0] sig = SIG_VALUE;
    reg [7:0]  shA = 0, shB = 0;       // SDRAM read latches as the NES last saw them (in the chain)
    reg [3:0]  cnt = 0;
    reg [3:0]  st = 0;
    reg [3:0]  cop = 0;
    reg [7:0]  cdata = 0;
    reg [15:0] nb = 0;                 // chain bit counter during a burst
    reg [7:0]  acc = 0;                // save: bits of the current byte
    reg        from_creg = 0;
    reg        engaged = 0;            // port B and the PPU RAM port are ours
    reg        pend = 0;               // one stream byte waiting
    reg [20:0] pend_a = 0;
    reg [7:0]  pend_d = 0;
    reg        overrun = 0;            // a stream byte arrived with one still waiting (status [4])

    localparam S_OFF = 4'd0, S_WAIT = 4'd1, S_IDLE = 4'd2, S_BURST = 4'd3, S_PPU = 4'd4,
               S_SDRD = 4'd5, S_SDWR = 4'd6, S_DONE = 4'd7, S_END = 4'd8, S_BUF = 4'd9, S_FB = 4'd10;
    reg  [7:0] cdata_a = 0;            // buffer address of a creg access

    // chain buffer: 256 x 8, written in this clock, read asynchronously
    // (distributed RAM, no block RAM)
    reg  [7:0] cbuf [0:255];
    reg        cb_we = 0;
    reg  [7:0] cb_wa = 0, cb_wd = 0;
    always @(posedge clk) if (cb_we) cbuf[cb_wa] <= cb_wd;
    wire [7:0] cb_ra = st == S_BURST ? nb[10:3] : cdata_a;
    wire [7:0] cb_q  = cbuf[cb_ra];


    // chain: bit_in -> shB -> shA -> sig -> top segment (joypads) -> NES -> ss_o
    assign ss_en    = st == S_BURST && nb != SS_BITS;
    wire   bit_in   = cop == 4'd7 ? cb_q[nb[2:0]] : ss_o;
    assign fb_en    = engaged;
    assign ss_top_i = sig[15];
    assign ss_mem   = engaged;
    assign sd_sel   = engaged;

    always @(posedge clk) begin
        if (ss_en) {sig, shA, shB} <= {sig, shA, shB, bit_in};
        else begin
            if (!busy) begin shA <= sd_doutA; shB <= sd_doutB; end
            if (!engaged) sig <= SIG_VALUE;
        end
    end

    wire session_c = sess_s[2];
    wire stream_mine = stream_stb && stream_addr[22] && stream_addr[21];
    wire stream_fb   = stream_stb && stream_addr[22] && !stream_addr[21] && stream_addr[20];
    always @(posedge clk) begin
        sess_s <= {sess_s[1:0], session};
        req_s  <= {req_s[1:0], req_t};
        st_c   <= {overrun, nes_ready, sig == SIG_VALUE, nes_ok, engaged};
        ss_mwe <= 0;
        sd_sync <= 0;
        sv_we  <= 0;
        cb_we  <= 0;
        fb_we  <= 0;
        if (stream_fb && engaged) begin   // a preview pixel (one clock; the state machine never touches the frame buffer meanwhile)
            fb_a <= stream_addr[15:0]; fb_wd <= stream_data[5:0]; fb_we <= 1;
        end
        if (stream_mine && engaged) begin
            if (pend) overrun <= 1;
            pend <= 1; pend_a <= stream_addr[20:0]; pend_d <= stream_data;
        end
        case (st)
        S_OFF: if (session_c) begin cnt <= 0; overrun <= 0; pend <= 0; st <= S_WAIT; end
        S_WAIT: begin   // the console must be held at a cycle boundary, and stay there a while
            if (!session_c) st <= S_OFF;
            else if (!nes_ready) cnt <= 0;
            else if (cnt == 4'd15) begin busy <= 1; engaged <= 1; st <= S_IDLE; end
            else cnt <= cnt + 1'd1;
        end
        S_IDLE: begin
            cnt <= 0;
            if (!session_c) begin
                // port B back to the NES and, in the same clock, the read
                // latches put back and the request edges resynchronised
                engaged <= 0; sd_oe <= 0; sd_we <= 0;
                sd_sync <= 1; sd_forceA <= shA; sd_forceB <= shB;
                st <= S_END;
            end else if (pend && !stream_mine) begin
                pend <= 0; from_creg <= 0; cop <= 4'd5;
                sd_addr <= {1'b1, pend_a}; sd_din <= pend_d; cdata <= pend_d; st <= S_SDWR;
            end else if (req_s[2] != req_s[1]) begin
                from_creg <= 1; cop <= op; cdata <= op_data; cdata_a <= op_addr[7:0]; result <= 8'h00;
                nb <= 0; acc <= 0;
                case (op)
                4'd0, 4'd1: st <= S_BUF;
                4'd2, 4'd3: begin ss_ma <= op_addr[10:0]; ss_md <= op_data; st <= S_PPU; end
                4'd4: begin sd_addr <= op_addr; st <= S_SDRD; end
                4'd5: begin sd_addr <= op_addr; sd_din <= op_data; st <= S_SDWR; end
                4'd8, 4'd9: begin fb_a <= op_addr[15:0]; fb_wd <= op_data[5:0]; st <= S_FB; end
                default: st <= S_BURST;   // 6 save, 7 load
                endcase
            end
        end
        S_BUF: begin
            if (cop == 4'd1) begin cb_we <= 1; cb_wa <= cdata_a; cb_wd <= cdata; end
            result <= cb_q;
            st <= S_DONE;
        end
        S_BURST: begin
            // one bit per clock, SS_BITS clocks without a break
            if (nb != SS_BITS) begin
                if (cop == 4'd6) begin
                    if (nb[2:0] == 3'd7 || nb == SS_BITS - 1'd1) begin
                        cb_we <= 1; cb_wa <= nb[10:3];
                        cb_wd <= acc | ({7'd0, ss_o} << nb[2:0]);
                        acc <= 0;
                    end else acc <= acc | ({7'd0, ss_o} << nb[2:0]);
                end
                nb <= nb + 1'd1;
            end else st <= S_DONE;
        end
        S_PPU: begin
            if (cnt == 0 && cop == 4'd3) ss_mwe <= 1;
            if (cnt == 4'd3) begin result <= ss_mq; st <= S_DONE; end
            cnt <= cnt + 1'd1;
        end
        S_SDRD: begin   // oe high 4 clocks (two request slots), data latched by then; low 3 clocks
            sd_oe <= cnt < 4'd4;
            if (cnt == 4'd5) result <= sd_doutB;
            if (cnt == 4'd6) st <= S_DONE;
            cnt <= cnt + 1'd1;
        end
        S_SDWR: begin   // we high 2 clocks (one request slot), low 2 so the next write is a new edge
            sd_we <= cnt < 4'd2;
            if (cnt == 4'd0 && sd_addr[21:13] == 9'b11_1100_000) begin
                sv_we <= 1; sv_wa <= sd_addr[12:0]; sv_wd <= cdata;
            end
            if (cnt == 4'd3) st <= from_creg ? S_DONE : S_IDLE;
            cnt <= cnt + 1'd1;
        end
        S_FB: begin
            if (cnt == 0 && cop == 4'd9) fb_we <= 1;
            if (cnt == 4'd2) begin result <= {2'b00, fb_q}; st <= S_DONE; end
            cnt <= cnt + 1'd1;
        end
        S_DONE: begin done_t <= ~done_t; st <= S_IDLE; end
        S_END: begin
            if (cnt < 4'd2) sd_sync <= 1;
            if (cnt == 4'd6) begin busy <= 0; st <= S_OFF; end
            cnt <= cnt + 1'd1;
        end
        default: st <= S_OFF;
        endcase
    end
endmodule

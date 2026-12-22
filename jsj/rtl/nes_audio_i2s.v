// NES audio to the external MAX98357A over I2S (mono, sent on both channels).
//
// NES side (clk, 21.6 MHz): the core's 16-bit offset-binary sample is
// box-averaged over 512 clocks (42.2 kHz, first null at 42.2 kHz, so the
// square-wave harmonics above ~20 kHz are attenuated before decimation
// instead of aliasing), then DC-blocked with the same one-pole high-pass
// as DOSPGA's gw_audio_pcm (y += x - x_prev - y/512, ~13 Hz corner) and
// shifted by gain_shift with saturation.
// Audio side (clk48, 48 MHz): BCLK = 48 MHz / 16 = 3 MHz, 64 BCLK per frame
// -> 46.875 kHz frames, inside the amplifier's 32-48 kHz range, integer
// divider so no edge jitter. The latest filtered sample is taken through a
// request/acknowledge handshake (same scheme as gw_audio_pcm), so a sample
// is never torn across the clock crossing. Output is muted for the first
// 32768 frames (0.7 s) so power-up and the first reset are silent.
//
// With TL_AUDIO defined (tangLoader build), the I2S transmitter is the
// platform's tl_audio_out (master volume, 2 dB steps; tangLoader fabric/audio)
// and 'level' sets the volume; otherwise gw_i2s_tx as before.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module nes_audio_i2s (
    input  wire        clk,         // NES clock
    input  wire        reset,       // clk domain: holds the filter at zero
    input  wire [15:0] sample,      // offset binary (NES core output)
    input  wire [1:0]  gain_shift,  // 0 = x1 .. 3 = x1/8 of the DC-blocked signal
    input  wire        clk48,
    input  wire        locked,      // clk48 PLL lock
    input  wire [4:0]  level,       // master volume (TL_AUDIO): 0 mute, 24 unity
`ifdef TL_HDMI_AUDIO
    input wire speaker_enable,
    output reg [15:0] hdmi_pcm = 0,
    output reg hdmi_toggle = 0,
`endif
    output wire        bclk, lrclk, data
);
    // ---------------- NES side: average, DC block, gain ----------------
    reg  [8:0]  acc_n = 0;
    reg  [24:0] acc = 0;
    reg         avg_valid = 0;
    reg  [15:0] avg = 0;
    always @(posedge clk) begin
        avg_valid <= 0;
        if (acc_n == 9'd511) begin
            avg <= (acc + sample) >> 9;
            avg_valid <= 1;
            acc <= 0;
        end else
            acc <= acc + sample;
        acc_n <= acc_n + 1'd1;
    end

    wire signed [15:0] x = {~avg[15], avg[14:0]};
    reg  signed [15:0] x_prev = 0;
    reg  signed [17:0] y = 0;
    wire signed [17:0] d  = $signed({{2{x[15]}}, x}) - $signed({{2{x_prev[15]}}, x_prev});
    wire signed [17:0] yn = d + y - (y >>> 9);
    wire signed [17:0] g  = y >>> gain_shift;
    function [15:0] sat16(input signed [17:0] v);
        sat16 = v > 18'sd32767 ? 16'h7fff : v < -18'sd32768 ? 16'h8000 : v[15:0];
    endfunction
    reg  [15:0] out_n = 0;           // filtered sample, clk domain
    always @(posedge clk)
        if (reset) begin
            x_prev <= 0; y <= 0; out_n <= 0;
        end else if (avg_valid) begin
            x_prev <= x;
            y      <= yn;
            out_n  <= sat16(g);      // g is from the previous y: one sample late, harmless
        end

    // ---------------- handshake into clk48 ----------------
    reg [1:0] ready = 0;
    always @(posedge clk48) ready <= {ready[0], locked};
    wire areset = !ready[1];

    reg        request = 0, ack = 0;
    reg [1:0]  req_s = 0, ack_s = 0;
    reg [15:0] held = 0, smp = 0;
    always @(posedge clk) begin      // answer each request with a stable sample
        req_s <= {req_s[0], request};
        if (req_s[1] != ack) begin
            held <= out_n;
            ack  <= req_s[1];
        end
    end

    wire frame;
    reg [15:0] startup = 0;
    always @(posedge clk48) begin
        ack_s <= {ack_s[0], ack};
        if (areset) begin
            request <= 0; smp <= 0; startup <= 0;
        end else begin
            if (ack_s[1] == request) smp <= held;    // held is stable once acked
            if (frame) begin
                if (ack_s[1] == request) request <= ~request;
                if (!startup[15]) startup <= startup + 1'd1;
            end
        end
    end

`ifdef TL_AUDIO
    // Hold each scaled mono sample steady across the pixel clock crossing.
`ifdef TL_HDMI_AUDIO
    wire [15:0] pcm;
    reg [1:0] speaker_sync = 3;
    always @(posedge clk48) begin
        speaker_sync <= {speaker_sync[0], speaker_enable};
    end
    reg [9:0] sample_div = 0;
    always @(posedge clk48) begin
        if (sample_div == 999) begin
            sample_div <= 0;
            hdmi_pcm <= pcm;
            hdmi_toggle <= !hdmi_toggle;
        end else sample_div <= sample_div + 1'b1;
    end
`endif
    tl_audio_out
`ifdef TL_HDMI_AUDIO
        #(.ROUTE_SPEAKER(1))
`endif
        tx (.clk48(clk48), .reset(areset), .level(level), .mute(!startup[15]),
`ifdef TL_HDMI_AUDIO
        .pcm_left(pcm), .speaker_enable(speaker_sync[1]), .data(data),
`else
        .data(data),
`endif
        .left(smp), .right(smp), .bclk(bclk), .lrclk(lrclk), .frame_start(frame));
`else
    reg [2:0] div = 0;
    wire tick = div == 3'd7;          // half_tick every 8 clocks: BCLK = 3 MHz
    always @(posedge clk48)
        div <= areset ? 3'd0 : div + 1'd1;

    gw_i2s_tx tx (.clk(clk48), .reset(areset), .half_tick(tick),
        .mute(!startup[15]), .left(smp), .right(smp),
        .bclk(bclk), .lrclk(lrclk), .data(data), .frame_start(frame));
`endif
endmodule

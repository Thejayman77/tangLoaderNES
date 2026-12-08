// Save-state simulation top (Verilator): GameLoader + NES + SDRAM model, the
// same glue as jsj/tl_nes/tl_nes_top.sv, driven by sim_main.cpp.
// JSJ Designs LLC, 2026. GPLv3.
`include "ss_bits.vh"
import configPackage::*;

module tb_ss (
    input             clk,
    input             loading,      // ROM bytes on rom_stb while high
    input             rom_stb,
    input       [7:0] rom_byte,
    input             pause,        // whole-system stall (nes_video's nes_pause on the board)
    input       [7:0] pad1,         // NES order: right left down up start select B A
    output      [5:0] color,
    output      [8:0] cycle,
    output      [8:0] scanline,
    output     [15:0] sample,
    output reg [63:0] mapper_flags = 0,
    output            loaded,
    // save states: the shell register port and byte stream (tl_nes_ss)
    input             creg_req,
    input             creg_we,
    input      [15:0] creg_addr,
    input       [7:0] creg_wdata,
    output            creg_ack,
    output      [7:0] creg_rdata,
    input             stream_stb,
    input      [23:0] stream_addr,
    input       [7:0] stream_data,
    output            ss_busy,
    // test only: the chain, driven directly (ss_test = 1)
    input             ss_test,
    input             ss_test_en,
    input             ss_test_i,
    output            ss_test_o
);

reg reset_nes = 1;
reg clkref = 0;
reg loading_r = 0;
always @(posedge clk) loading_r <= loading;
wire loader_reset = loading & ~loading_r;

wire [21:0] memory_addr_cpu, memory_addr_ppu;
wire memory_read_cpu, memory_read_ppu, memory_write_cpu, memory_write_ppu;
wire [7:0] memory_din_cpu, memory_din_ppu, memory_dout_cpu, memory_dout_ppu;
wire [2:0] joypad_out;
wire [1:0] joypad_clock;
wire [4:0] joypad1_data, joypad2_data;

wire ss_en, ss_i, ss_o, ss_ready, ss_ok, ss_mem, ss_mwe, ss_top_i, ss_top_o;
wire [10:0] ss_ma;
wire [7:0] ss_md, ss_mq;
wire       ss_en_n = ss_test ? ss_test_en : ss_en;
wire [5:0] color_n;
wire [8:0] cycle_n, scanline_n;
wire [15:0] sample_n;
NES nes(
    .ss_en(ss_en_n), .ss_i(ss_test ? ss_top_o_t : ss_top_o), .ss_o(ss_o), .ss_ready(ss_ready), .ss_ok(ss_ok),
    .ss_mem(ss_mem), .ss_ma(ss_ma), .ss_mwe(ss_mwe), .ss_md(ss_md), .ss_mq(ss_mq),
    .clk(clk), .pause(pause), .reset_nes(reset_nes), .cold_reset(1'b0),
    .sys_type(2'b00), .nes_div(),
    .mapper_flags(mapper_flags),
    .sample(sample_n), .color(color_n),
    .joypad_out(joypad_out), .joypad_clock(joypad_clock),
    .joypad1_data(joypad1_data), .joypad2_data(joypad2_data),
    .fds_busy(1'b0), .fds_eject(1'b0), .diskside_req(), .diskside(2'b00),
    .audio_channels(5'b11111),
    .cpumem_addr(memory_addr_cpu), .cpumem_read(memory_read_cpu), .cpumem_din(memory_din_cpu),
    .cpumem_write(memory_write_cpu), .cpumem_dout(memory_dout_cpu),
    .ppumem_addr(memory_addr_ppu), .ppumem_read(memory_read_ppu), .ppumem_write(memory_write_ppu),
    .ppumem_din(memory_din_ppu), .ppumem_dout(memory_dout_ppu),
    .bram_addr(), .bram_din(8'h00), .bram_dout(), .bram_write(), .bram_override(),
    .cycle(cycle_n), .scanline(scanline_n),
    .int_audio(1'b1), .ext_audio(1'b0),
    .apu_ce(), .gg(1'b0), .gg_code(129'd0), .gg_avail(), .gg_reset(1'b0), .emphasis(), .save_written()
);

// ROM loader
wire [21:0] loader_addr;
wire [7:0]  loader_write_data;
wire        loader_write, loader_done, loader_fail;
wire [63:0] loader_flags;
reg         loaded_r = 0;
assign loaded = loaded_r;
GameLoader loader(
    .clk(clk), .reset(loader_reset), .downloading(loading),
    .filetype(8'b0000_0010), .is_bios(1'b0), .invert_mirroring(1'b0),
    .indata(rom_byte), .indata_clk(rom_stb),
    .mem_addr(loader_addr), .mem_data(loader_write_data), .mem_write(loader_write),
    .bios_download(), .mapper_flags(loader_flags), .busy(), .done(loader_done),
    .error(loader_fail), .rom_loaded()
);

reg loader_write_mem = 0, loader_write_r = 0;
reg [7:0]  loader_write_data_mem = 0;
reg [21:0] loader_addr_mem = 0;
always @(posedge clk) begin
    loader_write_r <= loader_write;
    loader_write_mem <= loader_write || loader_write_r;
    if (loader_write) begin
        loader_addr_mem <= loader_addr;
        loader_write_data_mem <= loader_write_data;
    end
    if (loader_done) begin mapper_flags <= loader_flags; loaded_r <= 1; end
    if (loader_reset) loaded_r <= 0;
end

always @(posedge clk) begin
    clkref <= ~clkref;
    if (~loading && loading_r) begin
        reset_nes <= 0;
        clkref <= 1;
    end else if (loading && ~loading_r)
        reset_nes <= 1;
end

// save states (same wiring as jsj/tl_nes/tl_nes_top.sv)
wire sd_sel, ss_sd_oe, ss_sd_we, sd_sync, sv_we;
wire [21:0] ss_sd_addr;
wire [7:0] ss_sd_din, sd_forceA, sd_forceB, sv_wd;
wire [12:0] sv_wa;
wire fb_en, fb_we;
wire [15:0] fb_a;
wire [5:0] fb_wd, fb_q;
tl_nes_ss #(.SS_BITS(`SS_BITS)) ss (
    .fclk(clk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(creg_ack), .creg_rdata(creg_rdata),
    .clk(clk), .stream_stb(stream_stb), .stream_addr(stream_addr), .stream_data(stream_data),
    .busy(ss_busy), .ss_en(ss_en), .ss_top_i(ss_top_i), .ss_top_o(ss_top_o), .ss_o(ss_o),
    .nes_ready(ss_ready), .nes_ok(ss_ok),
    .ss_mem(ss_mem), .ss_ma(ss_ma), .ss_mwe(ss_mwe), .ss_md(ss_md), .ss_mq(ss_mq),
    .sd_sel(sd_sel), .sd_addr(ss_sd_addr), .sd_oe(ss_sd_oe), .sd_we(ss_sd_we), .sd_din(ss_sd_din),
    .sd_doutA(memory_din_ppu), .sd_doutB(memory_din_cpu),
    .sd_sync(sd_sync), .sd_forceA(sd_forceA), .sd_forceB(sd_forceB),
    .sv_we(sv_we), .sv_wa(sv_wa), .sv_wd(sv_wd)
,
    .fb_en(fb_en), .fb_a(fb_a), .fb_we(fb_we), .fb_wd(fb_wd), .fb_q(fb_q)
);
assign ss_test_o = ss_o;
// frame buffer stand-in for the previews (nes_video on the board)
reg [5:0] fbm [0:65535];
reg [5:0] fb_q_r = 0;
assign fb_q = fb_q_r;
always @(posedge clk) begin
    if (fb_en && fb_we) fbm[fb_a] <= fb_wd;
    fb_q_r <= fbm[fb_a];
end
// outputs held still while a session is on (as the board top does)
reg [5:0] color_h = 0; reg [8:0] cycle_h = 0, scanline_h = 0; reg [15:0] sample_h = 0;
always @(posedge clk) if (!ss_busy) begin color_h <= color_n; cycle_h <= cycle_n; scanline_h <= scanline_n; sample_h <= sample_n; end
assign color = ss_busy ? color_h : color_n;
assign cycle = ss_busy ? cycle_h : cycle_n;
assign scanline = ss_busy ? scanline_h : scanline_n;
assign sample = ss_busy ? sample_h : sample_n;

sdram_nes sdram (
    .ss_sync(sd_sync), .ss_forceA(sd_forceA), .ss_forceB(sd_forceB),
    .SDRAM_DQ(), .SDRAM_A(), .SDRAM_DQM(), .SDRAM_BA(), .SDRAM_nCS(), .SDRAM_nWE(),
    .SDRAM_nRAS(), .SDRAM_nCAS(), .SDRAM_CKE(),
    .clk(clk), .resetn(1'b1), .clkref(clkref), .busy(),
    .addrA(memory_addr_ppu), .weA(memory_write_ppu & ~sd_sel), .dinA(memory_dout_ppu),
    .oeA(memory_read_ppu & ~sd_sel), .doutA(memory_din_ppu),
    .addrB(loading ? loader_addr_mem : sd_sel ? ss_sd_addr : memory_addr_cpu),
    .weB(loader_write_mem || (sd_sel ? ss_sd_we : memory_write_cpu)),
    .dinB(loading ? loader_write_data_mem : sd_sel ? ss_sd_din : memory_dout_cpu),
    .oeB(~loading & (sd_sel ? ss_sd_oe : memory_read_cpu)), .doutB(memory_din_cpu),
    .rv_addr(20'd0), .rv_din(16'd0), .rv_ds(2'b00), .rv_dout(), .rv_req(1'b0), .rv_req_ack(), .rv_we(1'b0)
);

// Joypads (same as the board top, no turbo); in the state chain
reg [7:0] joypad_bits = 0, joypad_bits2 = 0;
reg [1:0] last_joypad_clock = 0;
wire ss_top_o_t;
always @(posedge clk)
    if (ss_en_n) {joypad_bits, joypad_bits2, last_joypad_clock} <= {joypad_bits, joypad_bits2, last_joypad_clock, ss_test ? ss_test_i : ss_top_i};
    else begin
        if (joypad_out[0]) begin joypad_bits <= pad1; joypad_bits2 <= 8'h00; end
        if (!joypad_clock[0] && last_joypad_clock[0]) joypad_bits <= {1'b1, joypad_bits[7:1]};
        if (!joypad_clock[1] && last_joypad_clock[1]) joypad_bits2 <= {1'b1, joypad_bits2[7:1]};
        last_joypad_clock <= joypad_clock;
    end
assign ss_top_o = joypad_bits[7];
assign ss_top_o_t = joypad_bits[7];
assign joypad1_data = {4'b0, joypad_bits[0]};
assign joypad2_data = {4'b0, joypad_bits2[0]};

endmodule

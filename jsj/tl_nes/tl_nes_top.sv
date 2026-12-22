//
// tangLoaderNES board top for the tangLoader platform (Tang Nano 20K + S3),
// derived from jsj/nano20k/jsj_nes_top.sv, itself from nand2mario's
// src/nestang_top.sv (NESTang v0.12, GPLv3). JSJ Designs LLC, 2026.
//
// tangLoader version (this file):
// - no iosys / picorv32: the tangLoader shell (../tangLoader/fabric/shell,
//   docs/SHELL.md) runs on fclk. The S3 picks the ROM on the SD card and the
//   shell streams its sectors into GameLoader (core_ctrl[0] = loading).
// - input: the tangLoader USB block (fabric/usb, docs/USB.md) on pins 27/28;
//   player 1/2 pads -> NES pads. X = turbo A, Y = turbo B (rate: register 0xB01).
// - the platform hotkey (tangLoader fabric/hotkeys): Select+Start held 1 s,
//   or Home/F12 on a keyboard, raises the shell's menu request; the S3 opens
//   the in-game menu (fabric/osd, docs/OSD.md): the console is paused
//   (core_ctrl[1]), the window is shown (core_ctrl[2]) over the dimmed picture,
//   and the pads are hidden from the game until every button is released.
// - audio: master volume (tangLoader fabric/audio, core register 0x800),
//   2 dB steps, set from the in-game menu or the web page.
// - save states (tl_nes_ss.sv, core registers 0xD00-0xD08, 0x1000-0x3FFF):
//   with the console paused, the S3 moves its whole state (one shift chain
//   through every state register, the PPU RAMs, the SDRAM areas) to and
//   from the card. While a session is on, video, audio and the battery-save
//   mirror's game writes are held still.
// - core_ctrl: [0] loading (ROM stream), [1] pause, [2] in-game menu shown
// - core_status: [0] ROM loaded, [1] load error, [2] NES running, [3] loading,
//   [4] the game's mapper is in this core (licensed North American boards)
//   core_info: mapper_flags[31:0]
//
// Earlier JSJ changes (jsj_nes_top.sv):
// - video: 1024x600 DVI genlocked to the NES (jsj/rtl/nes_video.sv) instead of
//   720p HDMI; video PLL 288 MHz -> 57.6 MHz pixel, and 48 MHz for USB
// - audio: external MAX98357A over I2S (jsj/rtl/nes_audio_i2s.v); onboard amp off
// - SNES/DS2 pad ports dropped (JSJ config.v defines neither); pins 27/28
//   are left free for the USB host
// - temporary input until USB: S1/S2 buttons (menu: S2 down, S1 confirm;
//   in game: S1 Start, S2 Select)
// - six LEDs for status
//

// `timescale 1ns / 100ps

`include "ss_bits.vh"
import configPackage::*;

module tl_nes_top (
    input sys_clk,

    // UART (unused)
    input UART_RXD,
    output UART_TXD,

    // LEDs, active low
    output [5:0] led,

    // I2S to the external MAX98357A (header 56/55/54); onboard amp enable
    output i2s_bclk,
    output i2s_lrclk,
    output i2s_din,
    output pa_en,

    // SDRAM - Tang SDRAM pmod 1.2 for primer 25k, on-chip 32-bit 8MB SDRAM for nano 20k
    output O_sdram_clk,
    output O_sdram_cke,
    output O_sdram_cs_n,            // chip select
    output O_sdram_cas_n,           // columns address select
    output O_sdram_ras_n,           // row address select
    output O_sdram_wen_n,           // write enable
    inout [SDRAM_DATA_WIDTH-1:0] IO_sdram_dq,      // bidirectional data bus
    output [SDRAM_ROW_WIDTH-1:0] O_sdram_addr,     // multiplexed address bus
    output [1:0] O_sdram_ba,        // two banks
    output [SDRAM_DATA_WIDTH/8-1:0] O_sdram_dqm,    

    // MicroSD
    output sd_clk,
    inout  sd_cmd,      // MOSI
    input  sd_dat0,     // MISO
    output sd_dat1,     // 1
    output sd_dat2,     // 1
    output sd_dat3,     // 1

    // SPI flash
    output flash_spi_cs_n,          // chip select
    input flash_spi_miso,           // master in slave out
    output flash_spi_mosi,          // mster out slave in
    output flash_spi_clk,           // spi clock
    output flash_spi_wp_n,          // write protect
    output flash_spi_hold_n,        // hold operations

`ifdef CONTROLLER_SNES
    // snes controllers
    output joy1_strb,
    output joy1_clk,
    input joy1_data,
    output joy2_strb,
    output joy2_clk,
    input joy2_data,
`endif

`ifdef CONTROLLER_DS2
    // dualshock controllers
    output ds_clk,
    input ds_miso,
    output ds_mosi,
    output ds_cs,
    output ds_clk2,
    input ds_miso2,
    output ds_mosi2,
    output ds_cs2,
`endif

    // USB host (tangLoader USB block): D+ 27, D- 28, external 22k pulldowns
    inout usb_dp,
    inout usb_dn,

    // GW_JTAG pads for the tangLoader shell (no .cst entries)
    input  tck_pad_i,
    input  tms_pad_i,
    input  tdi_pad_i,
    output tdo_pad_o,

    // HDMI TX
    output       tmds_clk_n,
    output       tmds_clk_p,
    output [2:0] tmds_d_n,
    output [2:0] tmds_d_p
);

// Core settings
wire arm_reset = 0;
wire [1:0] system_type = 2'b0;
wire pal_video = 0;
wire [1:0] scanlines = 2'b0;
wire joy_swap = 0;
wire mirroring_osd = 0;
wire overscan_osd = 0;
wire famicon_kbd = 0;
wire [3:0] palette_osd = 0;
wire [2:0] diskside_osd = 0;
wire blend = 0;
wire bk_save = 0;

// NES signals
reg reset_nes = 1;
reg clkref;
wire [5:0] color;
wire [15:0] sample;
wire [8:0] scanline;
wire [8:0] cycle;
wire [2:0] joypad_out;
wire joypad_strobe = joypad_out[0];
wire [1:0] joypad_clock;
wire [4:0] joypad1_data, joypad2_data;

wire sdram_busy;
wire [21:0] memory_addr_cpu, memory_addr_ppu;
wire memory_read_cpu, memory_read_ppu;
wire memory_write_cpu, memory_write_ppu;
wire [7:0] memory_din_cpu, memory_din_ppu;
wire [7:0] memory_dout_cpu, memory_dout_ppu;

reg [7:0] joypad_bits, joypad_bits2;
reg [1:0] last_joypad_clock;
wire [31:0] dbgadr;
wire [1:0] dbgctr;

wire [1:0] nes_ce;

wire loading;                 // from iosys or game_data
wire [4:0] vol_level;          // master volume (tl_audio_ctl -> nes_audio_i2s)
wire       pause_c;            // in-game menu: pause requested (clk domain)
wire       nes_pause;          // the NES is paused (nes_video picks the moment)
wire [7:0] loader_do;
wire loader_do_valid;
wire        cdc_stb;            // shell stream byte (clk domain)
wire [23:0] cdc_addr;
wire        sv_restore = cdc_stb & cdc_addr[22] & ~cdc_addr[21] & ~cdc_addr[20];   // stream addr[22:20] = 100: save RAM restore (docs/SAVES.md); 11x: save-state SDRAM, 101: preview pixels

// the SDRAM's iosys port is idle (no soft CPU)
wire        rv_req_ack;
wire [15:0] rv_dout;

// Controller
wire [7:0] joy_rx[0:1], joy_rx2[0:1];     // 6 RX bytes for all button/axis state
wire [7:0] usb_btn, usb_btn2;
wire usb_btn_x, usb_btn_y, usb_btn_x2, usb_btn_y2;
wire usb_conerr, usb_conerr2;
wire auto_a, auto_b, auto_a2, auto_b2;

wire [11:0] joy1_btns, joy2_btns;   // [7:0] NES: right left down up start select B A
                                    // [8] turbo A, [9] turbo B, [10] L, [11] R

// NES gamepad
wire [7:0]NES_gamepad_button_state;
wire NES_gamepad_data_available;
wire [7:0]NES_gamepad_button_state2;
wire NES_gamepad_data_available2;

// Loader
wire [21:0] loader_addr;
wire [7:0] loader_write_data;
reg loading_r;
always @(posedge clk) loading_r <= loading;
wire loader_reset = loading & ~loading_r;
wire loader_write;
wire [63:0] loader_flags;
reg  [63:0] mapper_flags;
// cart options 0xB02 (written by the S3 at launch, before the game starts; docs/SAVES.md):
// [0] SOROM: MMC1 16 KB RAM banking, [1] 32 KB battery RAM (MMC5 EWROM): all of it counts
reg  [1:0] cart_opt = 0;                // fclk
reg  [1:0] cart_s0 = 0, cart_s = 0;     // clk
always @(posedge clk) begin cart_s0 <= cart_opt; cart_s <= cart_s0; end
wire loader_done, loader_fail;
wire loader_busy, loaded;
wire type_nes = 1'b1;  // (menu_index == 0) || (menu_index == {2'd0, 6'h1});
wire type_bios = 1'b0; // (menu_index == 2);
wire is_bios = 0;      //type_bios;
wire type_fds = 1'b0;  // (menu_index == {2'd1, 6'h1});
wire type_nsf = 1'b0;  // (menu_index == {2'd2, 6'h1});

wire int_audio;         // for VCR6
wire ext_audio;

///////////////////////////
// Clocks
///////////////////////////

wire clk;       // 21.6 MHz machine clock
wire fclk;      // 3x clk SDRAM clock
wire hclk;      // pixel clock: 57.6 MHz (1024x600)
wire hclk5;     // 5x pixel clock: 288 MHz
wire clk48;     // 48 MHz: USB host (later) and I2S
wire vlock;     // video PLL lock

wire nlock, clocks_ready;
wire rst_c, rst_f, rst_h, rst48;
wire sys_resetn = !rst_c;
tl_pll_qualify qualify (.ref_clk(clk27), .pll_lock(vlock && nlock), .ready(clocks_ready));
tl_domain_reset #(.HOLD_CYCLES(256)) reset_machine (.clk(clk), .async_reset(!clocks_ready), .reset(rst_c));
tl_domain_reset #(.HOLD_CYCLES(256)) reset_fabric (.clk(fclk), .async_reset(!clocks_ready), .reset(rst_f));
tl_domain_reset #(.HOLD_CYCLES(256)) reset_pixel (.clk(hclk), .async_reset(!clocks_ready), .reset(rst_h));
tl_domain_reset reset_usb (.clk(clk48), .async_reset(!clocks_ready || rst_f), .reset(rst48));

`ifndef VERILATOR

`ifdef PRIMER
assign nlock = 1'b1; // Legacy Primer path; qualification coverage is for Nano20K.
// sysclk 50Mhz
gowin_pll_27 pll_27 (.clkin(sys_clk), .clkout0(clk27));      // Primer25K: PLL to generate 27Mhz from 50Mhz
gowin_pll_nes pll_nes (.clkin(sys_clk), .clkout0(clk), .clkout1(fclk), .clkout2(O_sdram_clk));
`else
// sys_clk 27Mhz
assign clk27 = sys_clk;       // Nano20K: native 27Mhz system clock
// Native PLL: 27 MHz / 5 * 12 = 64.8 MHz; /3 = 21.6 MHz NES clock.
// Preserve the established SDRAM phase (PSDA=10) and every static setting.
rPLL #(
    .FCLKIN("27"),
    .DYN_IDIV_SEL("false"), .IDIV_SEL(4),
    .DYN_FBDIV_SEL("false"), .FBDIV_SEL(11),
    .DYN_ODIV_SEL("false"), .ODIV_SEL(8),
    .PSDA_SEL("1010"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
    .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
    .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
    .CLKFB_SEL("internal"),
    .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
    .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
    .DEVICE("GW2AR-18C")
) pll_nes (
    .CLKIN(sys_clk), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
    .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
    .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd15),
    .CLKOUT(fclk), .LOCK(nlock), .CLKOUTP(O_sdram_clk), .CLKOUTD(), .CLKOUTD3(clk)
);
`endif  // PRIMER

// 27 * 32 / 3 = 288 MHz (VCO 576), CLKOUTD /6 = 48 MHz; CLKDIV /5 = 57.6 MHz.
// Board-checked with jsj/video_test (48 MHz measured exact against the crystal).
rPLL #(
    .FCLKIN("27"),
    .DYN_IDIV_SEL("false"), .IDIV_SEL(2),
    .DYN_FBDIV_SEL("false"), .FBDIV_SEL(31),
    .DYN_ODIV_SEL("false"), .ODIV_SEL(2),
    .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
    .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
    .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
    .CLKFB_SEL("internal"),
    .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
    .DYN_SDIV_SEL(6), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
    .DEVICE("GW2AR-18C")
) pll_video (
    .CLKIN(clk27), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
    .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
    .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0),
    .CLKOUT(hclk5), .LOCK(vlock), .CLKOUTP(), .CLKOUTD(clk48), .CLKOUTD3()
);

CLKDIV #(.DIV_MODE("5"), .GSREN("false")) div5 (
    .CLKOUT(hclk),
    .HCLKIN(hclk5),
    .RESETN(clocks_ready),
    .CALIB(1'b0)
);

`else   // verilator

// dummy clocks for verilator
assign clk = sys_clk;
assign fclk = sys_clk;
assign clk27 = sys_clk;
assign hclk = sys_clk;
assign hclk5 = sys_clk;
assign clk48 = sys_clk;
assign nlock = 1'b1;
assign vlock = 1'b1;

`endif  // verilator

wire [31:0] status;


// Save states
wire ss_en, ss_o, ss_ready, ss_ok, ss_mem, ss_mwe, ss_top_i, ss_top_o, ss_busy;
wire [10:0] ss_ma;
wire [7:0] ss_md, ss_mq;
wire sd_sel, ss_sd_oe, ss_sd_we, sd_sync, ss_sv_we;
wire [21:0] ss_sd_addr;
wire [7:0] ss_sd_din, sd_forceA, sd_forceB, ss_sv_wd;
wire [12:0] ss_sv_wa;
wire ss_ack;
wire mapper_ok;                 // NES: the game's mapper is in this core (core_status[4])
wire [7:0] ss_rdata;
wire fb_en, fb_we;
wire [15:0] fb_a;
wire [5:0] fb_wd, fb_q;
wire [5:0] color_n;
wire [8:0] cycle_n, scanline_n;
wire [15:0] sample_n;

// Main NES machine
NES nes(
    .ss_en(ss_en), .ss_i(ss_top_o), .ss_o(ss_o), .ss_ready(ss_ready), .ss_ok(ss_ok), .mapper_ok(mapper_ok),
    .ss_mem(ss_mem), .ss_ma(ss_ma), .ss_mwe(ss_mwe), .ss_md(ss_md), .ss_mq(ss_mq),
    .clk(clk), .pause(nes_pause), .reset_nes(reset_nes), .cold_reset(1'b0),
    .sys_type(system_type), .nes_div(nes_ce),
    .mapper_flags({mapper_flags[63:36], cart_s[0], mapper_flags[34:0]}),
    .sample(sample_n), .color(color_n),
    .joypad_out(joypad_out), .joypad_clock(joypad_clock), 
    .joypad1_data(joypad1_data), .joypad2_data(joypad2_data),

    .fds_busy(), .fds_eject(), .diskside_req(), .diskside(),        // disk system
    .audio_channels(5'b11111),  // enable all channels
    
    .cpumem_addr(memory_addr_cpu),
    .cpumem_read(memory_read_cpu),
    .cpumem_din(memory_din_cpu),
    .cpumem_write(memory_write_cpu),
    .cpumem_dout(memory_dout_cpu),
    .ppumem_addr(memory_addr_ppu),
    .ppumem_read(memory_read_ppu),
    .ppumem_write(memory_write_ppu),
    .ppumem_din(memory_din_ppu),
    .ppumem_dout(memory_dout_ppu),

    .bram_addr(), .bram_din(), .bram_dout(), .bram_write(), .bram_override(),

    .cycle(cycle_n), .scanline(scanline_n),
    .int_audio(int_audio),    // VRC6
    .ext_audio(ext_audio),

    .apu_ce(), .gg(), .gg_code(), .gg_avail(), .gg_reset(), .emphasis(), .save_written()
);

// loader_write -> clock when data available
reg loader_write_mem;
reg [7:0] loader_write_data_mem;
reg [21:0] loader_addr_mem;
reg loader_write_r, sv_restore_r;

always @(posedge clk) begin
    loader_write_mem <= 0;
    loader_write_r <= loader_write;
    sv_restore_r <= sv_restore;

    loader_write_mem <= loader_write || loader_write_r || sv_restore || sv_restore_r;   // width 2
	if (loader_write) begin
		loader_addr_mem <= loader_addr;
		loader_write_data_mem <= loader_write_data;
	end else if (sv_restore) begin   // save RAM lives at SDRAM 0x3C0000 (mappers' prg_ram); up to 32 KB
		loader_addr_mem <= {7'b11_1100_0, cdc_addr[14:0]};
		loader_write_data_mem <= loader_do;
	end

    if (loader_done)
        mapper_flags <= loader_flags;
end

// While a save-state session is on, the NES's own outputs are held still
// (its registers are being moved), and port B belongs to tl_nes_ss.
reg [5:0] color_h = 0; reg [8:0] cycle_h = 0, scanline_h = 0; reg [15:0] sample_h = 0;
always @(posedge clk) if (!ss_busy) begin color_h <= color_n; cycle_h <= cycle_n; scanline_h <= scanline_n; sample_h <= sample_n; end
assign color    = ss_busy ? color_h : color_n;
assign cycle    = ss_busy ? cycle_h : cycle_n;
assign scanline = ss_busy ? scanline_h : scanline_n;
assign sample   = ss_busy ? sample_h : sample_n;

// From sdram_nes.v or sdram_sim.v
sdram_nes sdram (
    .clk(fclk), .clkref(clkref), .resetn(!rst_f), .busy(sdram_busy),
    .ss_sync(sd_sync), .ss_forceA(sd_forceA), .ss_forceB(sd_forceB),

    .SDRAM_DQ(IO_sdram_dq), .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba), 
    .SDRAM_nCS(O_sdram_cs_n), .SDRAM_nWE(O_sdram_wen_n), .SDRAM_nRAS(O_sdram_ras_n), 
    .SDRAM_nCAS(O_sdram_cas_n), .SDRAM_CKE(O_sdram_cke), .SDRAM_DQM(O_sdram_dqm), 

    // PPU
    .addrA(memory_addr_ppu), .weA(memory_write_ppu & ~sd_sel), .dinA(memory_dout_ppu),
    .oeA(memory_read_ppu & ~sd_sel), .doutA(memory_din_ppu),

    // CPU (save-state session: tl_nes_ss)
    .addrB(loading ? loader_addr_mem : sd_sel ? ss_sd_addr : memory_addr_cpu),
    .weB(loader_write_mem || (sd_sel ? ss_sd_we : memory_write_cpu)),
    .dinB(loading ? loader_write_data_mem : sd_sel ? ss_sd_din : memory_dout_cpu),
    .oeB(~loading & (sd_sel ? ss_sd_oe : memory_read_cpu)), .doutB(memory_din_cpu),

    // iosys port: never requested
    .rv_addr(20'd0), .rv_din(16'd0),
    .rv_ds(2'b00), .rv_dout(rv_dout), .rv_req(1'b0), .rv_req_ack(rv_req_ack), .rv_we(1'b0)
);

// ROM parser
GameLoader loader(
    .clk(clk), .reset(~sys_resetn | loader_reset), .downloading(loading), 
    .filetype({4'b0000, type_nsf, type_fds, type_nes, type_bios}),
    .is_bios(is_bios), .invert_mirroring(1'b0),
    .indata(loader_do), .indata_clk(loader_do_valid),

    .mem_addr(loader_addr), .mem_data(loader_write_data), .mem_write(loader_write),
    .bios_download(),
    .mapper_flags(loader_flags), .busy(loader_busy), .done(loader_done),
    .error(loader_fail), .rom_loaded()
);

assign int_audio = 1;
assign ext_audio = (mapper_flags[7:0] == 19) | (mapper_flags[7:0] == 24) | (mapper_flags[7:0] == 26);

always @(posedge clk) begin
    clkref <= ~clkref;
    if (~loading && loading_r) begin
        reset_nes <= 0;
        clkref <= 1;
    end else if (loading && ~loading_r)
        reset_nes <= 1;
    if (~sys_resetn)
        reset_nes <= 1;
end

///////////////////////////
// Peripherals
///////////////////////////

`ifdef VERILATOR

// For verilator, the only peripheral is the compiled-in game data 
GameData game_data(
    .clk(clk), .reset(~sys_resetn), .downloading(loading), 
    .odata(loader_do), .odata_clk(loader_do_valid));
assign cdc_stb = 1'b0;
assign cdc_addr = 24'h0;

`else

// For the physical board: HDMI, the tangLoader shell, USB
wire overlay;                   // in-game menu shown (hclk domain)
wire [10:0] overlay_x;
wire [9:0]  overlay_y;
wire [15:0] overlay_color;      // from tl_osd
wire        osd_nodim;          // tl_osd register 0x901 [7]: picture not dimmed (save-state previews)

// Video: 1024x600 DVI, genlocked to the NES. Picture options come from core
// register 0xB00 (in-game menu): [3] hide overscan (rows 0-7, 232-239 black), [0] fill 4:3 instead of 8:7, [1] sharp
// (nearest) instead of smooth, [2] stretch to the full width (over [0]).
// Power-up values from the build options.
wire genlocked;
`ifdef JSJ_ASPECT_43
localparam VO_ASPECT = 1'b1;
`else
localparam VO_ASPECT = 1'b0;
`endif
`ifdef JSJ_NEAREST
localparam VO_SHARP = 1'b1;
`else
localparam VO_SHARP = 1'b0;
`endif
wire [7:0] vlog_data;                           // nes_video frame log (fclk)
reg  [3:0] vid_opt = {2'b0, VO_SHARP, VO_ASPECT};      // fclk; [3] hide overscan
reg [3:0] vid_opt_s0 = {2'b0, VO_SHARP, VO_ASPECT}, vid_opt_h = {2'b0, VO_SHARP, VO_ASPECT};
always @(posedge hclk) begin vid_opt_s0 <= vid_opt; vid_opt_h <= vid_opt_s0; end
`ifdef TL_HDMI_AUDIO
wire [15:0] hdmi_pcm;
wire hdmi_toggle;
wire [1:0] audio_route;
wire speaker_dvi;
`endif
nes_video u_video (
`ifdef TL_HDMI_AUDIO
    .speaker_dvi(speaker_dvi), .hdmi_enable(audio_route[1]),
    .hdmi_pcm(hdmi_pcm), .hdmi_toggle(hdmi_toggle),
`endif

    .clk(clk), .resetn(sys_resetn),
    .color(color), .cycle(cycle), .scanline(scanline),
    .fb_en(fb_en), .fb_a(fb_a), .fb_we(fb_we), .fb_wd(fb_wd), .fb_q(fb_q),
    .aspect(vid_opt_h[0]), .wide(vid_opt_h[2]),
    .smooth(~vid_opt_h[1]), .hide_os(vid_opt_h[3]),
    .pause_req(pause_c), .nes_pause(nes_pause), .nes_held(ss_ready),
    .overlay(overlay), .dim(~osd_nodim), .overlay_x(overlay_x), .overlay_y(overlay_y),
    .overlay_color(overlay_color),
    .pclk(hclk), .sclk(hclk5), .plock(!rst_h),
    .locked_led(genlocked),
    .dbg_clk(fclk), .dbg_addr(creg_addr[7:0]), .dbg_data(vlog_data),
    .tmds_clk_n(tmds_clk_n), .tmds_clk_p(tmds_clk_p),
    .tmds_d_n(tmds_d_n), .tmds_d_p(tmds_d_p)
);

// Audio: I2S to the external MAX98357A; onboard amplifier disabled
nes_audio_i2s u_audio (
`ifdef TL_HDMI_AUDIO
    .speaker_enable(audio_route[0]),
    .hdmi_pcm(hdmi_pcm), .hdmi_toggle(hdmi_toggle),
`endif

    .clk(clk), .reset(~sys_resetn | reset_nes), .sample(sample), .gain_shift(2'd1),
    .clk48(clk48), .locked(!rst48), .level(vol_level),
    .bclk(i2s_bclk), .lrclk(i2s_lrclk), .data(i2s_din)
);
assign pa_en = 1'b0;

// Controller input
`ifdef CONTROLLER_SNES
controller_snes joy1_snes (
    .clk(clk), .resetn(sys_resetn), .buttons(joy1_btns),
    .joy_strb(joy1_strb), .joy_clk(joy1_clk), .joy_data(joy1_data)
);
controller_snes joy2_snes (
    .clk(clk), .resetn(sys_resetn), .buttons(joy2_btns),
    .joy_strb(joy2_strb), .joy_clk(joy2_clk), .joy_data(joy2_data)
);
`endif

`ifdef CONTROLLER_DS2
controller_ds2 joy1_ds2 (
    .clk(clk), .snes_buttons(joy1_btns),
    .ds_clk(ds_clk), .ds_miso(ds_miso), .ds_mosi(ds_mosi), .ds_cs(ds_cs) 
);
controller_ds2 joy2_ds2 (
   .clk(clk), .snes_buttons(joy2_btns),
   .ds_clk(ds_clk2), .ds_miso(ds_miso2), .ds_mosi(ds_mosi2), .ds_cs(ds_cs2) 
);
`endif

// ---------------------------------------------------------------- tangLoader shell + USB
// Shell on fclk (64.8 MHz; the GW_JTAG oversampler needs >= ~54 MHz).
wire        sh_rom_wr, sh_rom_ready;
wire [23:0] sh_rom_addr, sh_core_ctrl;
wire [7:0]  sh_rom_data;
wire        creg_req, creg_we, creg_ack;
wire [15:0] creg_addr;
wire [7:0]  creg_wdata, creg_rdata;
wire [15:0] usb_pad1_f, usb_pad2_f;     // fclk domain
wire        sd_mosi, sd_cs_n;
assign sd_cmd = sd_mosi;
assign sd_dat3 = sd_cs_n;
assign sd_dat1 = 1'b1;
assign sd_dat2 = 1'b1;
assign UART_TXD = 1'b1;
assign flash_spi_cs_n = 1'b1;
assign flash_spi_mosi = 1'b1;
assign flash_spi_clk = 1'b0;
assign flash_spi_wp_n = 1'b1;
assign flash_spi_hold_n = 1'b1;

// clk-domain status into the shell (quasi-static)
reg  loaded_r = 0, failed_r = 0;
always @(posedge clk) begin
    if (loader_reset) begin loaded_r <= 0; failed_r <= 0; end
    if (loader_done) loaded_r <= 1;
    if (loader_fail) failed_r <= 1;
end
reg  [4:0] st_f0 = 0, st_f = 0;
always @(posedge fclk) begin
    st_f0 <= {mapper_ok, loading, ~reset_nes, failed_r, loaded_r}; st_f <= st_f0;
end
// core register port: USB block 0x000-0x7FF, volume 0x800, in-game menu 0x900,
// battery save 0xA00 + mirror 0x8000-0x9FFF, picture options 0xB00, turbo 0xB01
wire       usb_ack, aud_ack, osd_ack, sav_ack;
wire [7:0] usb_rdata, aud_rdata, osd_rdata, sav_rdata;
reg        vo_ack = 0;
reg  [1:0] turbo = 2'd2;                // 0 off, 1 = 10/s, 2 = 15/s, 3 = 30/s (fclk)
reg  [2:0] vlog_p = 0;                  // frame log 0xC00-0xCFF: data 3 clocks after the address
reg  [1:0] vo_a = 0;
always @(posedge fclk) begin
    vo_ack <= creg_req && creg_addr[15:2] == 14'h02C0;  // 0xB00-0xB03
    vo_a <= creg_addr[1:0];
    vlog_p <= {vlog_p[1:0], creg_req && creg_addr[15:8] == 8'h0C};
    if (creg_req && creg_we && creg_addr == 16'h0B00) vid_opt <= creg_wdata[3:0];
    if (creg_req && creg_we && creg_addr == 16'h0B01) turbo <= creg_wdata[1:0];
    if (creg_req && creg_we && creg_addr == 16'h0B02) cart_opt <= creg_wdata[1:0];
end
assign creg_ack = usb_ack | aud_ack | osd_ack | sav_ack | vo_ack | vlog_p[2] | ss_ack;
assign creg_rdata = usb_ack ? usb_rdata : aud_ack ? aud_rdata : osd_ack ? osd_rdata :
                    vo_ack ? (vo_a == 0 ? {4'd0, vid_opt} : vo_a == 1 ? {6'd0, turbo} : vo_a == 2 ? {6'd0, cart_opt} : 8'd0) :
                    vlog_p[2] ? vlog_data :
                    ss_ack ? ss_rdata : sav_rdata;

tl_nes_ss #(.SS_BITS(`SS_BITS)) ss (
    .fclk(fclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(ss_ack), .creg_rdata(ss_rdata),
    .clk(clk), .stream_stb(cdc_stb), .stream_addr(cdc_addr), .stream_data(loader_do),
    .busy(ss_busy), .ss_en(ss_en), .ss_top_i(ss_top_i), .ss_top_o(ss_top_o), .ss_o(ss_o),
    .nes_ready(ss_ready), .nes_ok(ss_ok),
    .ss_mem(ss_mem), .ss_ma(ss_ma), .ss_mwe(ss_mwe), .ss_md(ss_md), .ss_mq(ss_mq),
    .sd_sel(sd_sel), .sd_addr(ss_sd_addr), .sd_oe(ss_sd_oe), .sd_we(ss_sd_we), .sd_din(ss_sd_din),
    .sd_doutA(memory_din_ppu), .sd_doutB(memory_din_cpu),
    .sd_sync(sd_sync), .sd_forceA(sd_forceA), .sd_forceB(sd_forceB),
    .sv_we(ss_sv_we), .sv_wa(ss_sv_wa), .sv_wd(ss_sv_wd)
,
    .fb_en(fb_en), .fb_a(fb_a), .fb_we(fb_we), .fb_wd(fb_wd), .fb_q(fb_q)
);
// battery save: every CPU write to the save RAM (SDRAM 0x3C0000-0x3C1FFF) is
// mirrored where the S3 can read it while the game runs; restores come from
// the stream (sv_restore)
// (a save-state load writes the save RAM too: counted as a game write, so
// the next auto-save stores it)
// 32 KB battery RAM (cart_opt[1]): writes above the first 8 KB count too (the S3
// reads those pages from SDRAM); restores above 8 KB go to SDRAM only
wire sv_game_any = memory_write_cpu && memory_addr_cpu[21:15] == 7'b11_1100_0 && !loading && !ss_busy;
wire sv_game_w = sv_game_any && memory_addr_cpu[14:13] == 2'b00;
wire sv_rest_lo = sv_restore && cdc_addr[14:13] == 2'b00;
tl_save_mirror #(.AW(13)) save_mirror (
    .clk(clk), .we(sv_rest_lo | sv_game_w | ss_sv_we), .count(sv_game_w | (sv_game_any & cart_s[1]) | ss_sv_we),
    .wa(sv_restore ? cdc_addr[12:0] : ss_sv_we ? ss_sv_wa : memory_addr_cpu[12:0]),
    .wd(sv_restore ? loader_do : ss_sv_we ? ss_sv_wd : memory_dout_cpu),
    .rclk(fclk), .creg_req(creg_req), .creg_addr(creg_addr), .creg_ack(sav_ack), .creg_rdata(sav_rdata)
);
wire       menu_req_f;
tl_hotkeys #(.CLK_HZ(64800000), .RESETTABLE(1)) hotkeys (
    .clk(fclk), .rst(rst_f), .pad1(usb_pad1_f), .pad2(usb_pad2_f), .menu_req(menu_req_f)
);
tl_audio_ctl
`ifdef TL_HDMI_AUDIO
    #(.ROUTABLE(1), .DVI_SELECT(1))
`endif
vol (
`ifdef TL_HDMI_AUDIO
    .route(audio_route), .speaker_dvi(speaker_dvi),
`endif
    .clk(fclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(aud_ack), .creg_rdata(aud_rdata), .vol_up(1'b0), .vol_down(1'b0),
    .level(vol_level), .mute()
);
// in-game menu window: stream bytes with addr[23] set, drawn over nes_video
tl_osd #(.COLS(32), .ROWS(14), .X0(256), .Y0(76)) osd (
    .wclk(fclk), .wr(sh_rom_wr && sh_rom_addr[23]), .waddr(sh_rom_addr[9:0]), .wdata(sh_rom_data),
    .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(osd_ack), .creg_rdata(osd_rdata),
    .pclk(hclk), .x(overlay_x), .y(overlay_y), .color(overlay_color), .nodim(osd_nodim)
);
reg [1:0] osd_h = 0;
always @(posedge hclk) osd_h <= {osd_h[0], sh_core_ctrl[2]};
assign overlay = osd_h[1];

tl_shell #(.CORE_ID(8'h02), .FILT(4), .CLK_KHZ(64800), .RESETTABLE(1)) shell (
    .clk(fclk), .rst(rst_f),
    .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
    .sd_clk(sd_clk), .sd_mosi(sd_mosi), .sd_cs_n(sd_cs_n), .sd_miso(sd_dat0),
    .rom_wr(sh_rom_wr), .rom_addr(sh_rom_addr), .rom_data(sh_rom_data), .rom_ready(sh_rom_ready),
    .core_ctrl(sh_core_ctrl), .core_status({11'h0, st_f}), .core_info(mapper_flags[31:0]),
    .menu_req(menu_req_f),
    .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(creg_ack), .creg_rdata(creg_rdata)
);

// ROM bytes into GameLoader (clk domain); addr[23] bytes go to the in-game menu
wire cdc_ready;
assign sh_rom_ready = sh_rom_addr[23] ? 1'b1 : cdc_ready;
tl_stream_cdc rom_cdc (
    .sclk(fclk), .rom_wr(sh_rom_wr && !sh_rom_addr[23]), .rom_addr(sh_rom_addr), .rom_data(sh_rom_data),
    .rom_ready(cdc_ready), .cclk(clk), .stb(cdc_stb), .addr(cdc_addr), .data(loader_do)
);
assign loader_do_valid = cdc_stb & ~cdc_addr[22];   // ROM bytes to GameLoader
reg [1:0] load_s = 0, pause_s = 0, osd_s = 0;
always @(posedge clk) begin
    load_s <= {load_s[0], sh_core_ctrl[0]};
    pause_s <= {pause_s[0], sh_core_ctrl[1]};
    osd_s <= {osd_s[0], sh_core_ctrl[2]};
end
assign loading = load_s[1];
assign pause_c = pause_s[1];

// USB input block (48 MHz) with its register port on fclk
tl_usb_port #(.RESETTABLE(1)) usb (
    .clk(fclk), .rst(rst_f), .clk48(clk48), .rst48(rst48), .usb_dp(usb_dp), .usb_dn(usb_dn),
    .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
    .creg_ack(usb_ack), .creg_rdata(usb_rdata), .pad1(usb_pad1_f), .pad2(usb_pad2_f)
);
// pads change at most once per ms: plain synchronisers into clk
reg [15:0] p1_s0 = 0, p1 = 0, p2_s0 = 0, p2 = 0;
always @(posedge clk or posedge rst_c)
    if (rst_c) begin p1_s0 <= 0; p1 <= 0; p2_s0 <= 0; p2 <= 0; end
    else begin p1_s0 <= usb_pad1_f; p1 <= p1_s0; p2_s0 <= usb_pad2_f; p2 <= p2_s0; end
// pad bits (docs/USB.md): 0 up 1 down 2 left 3 right 4 A 5 B 6 X 7 Y 8 L 9 R 10 select 11 start 14 home
function [11:0] nes_btns(input [15:0] p);
    nes_btns = {p[9], p[8], p[7], p[6], p[3], p[2], p[1], p[0], p[11], p[10], p[5], p[4]};
endfunction
// while the in-game menu is open, and afterwards until every button is up,
// the game sees no buttons (the menu's own presses must not reach it)
reg pad_block = 0;
always @(posedge clk or posedge rst_c)
    if (rst_c) pad_block <= 0;
    else if (osd_s[1]) pad_block <= 1;
    else if ((p1 | p2) == 16'h0) pad_block <= 0;
assign joy1_btns = pad_block ? 12'h0 : nes_btns(p1);
assign joy2_btns = pad_block ? 12'h0 : nes_btns(p2);


// Turbo: X/Y press A/B on for N frames, off for N frames (register 0xB01:
// 0 off, 1 = 3 frames = 10/s, 2 = 2 frames = 15/s, 3 = 1 frame = 30/s).
// Frame-locked, so every press lasts whole frames and the game sees each one.
// A press starts "on" at once.
reg [1:0] turbo_s0 = 2'd2, turbo_c = 2'd2;
reg       tb_frame_q = 0;
always @(posedge clk) begin turbo_s0 <= turbo; turbo_c <= turbo_s0; tb_frame_q <= scanline == 9'd241; end
wire       tb_frame = scanline == 9'd241 && !tb_frame_q;   // once per frame
wire [1:0] tb_half = turbo_c == 2'd1 ? 2'd3 : turbo_c == 2'd2 ? 2'd2 : 2'd1;
wire [3:0] tb_btn = {joy2_btns[9], joy2_btns[8], joy1_btns[9], joy1_btns[8]};
reg  [1:0] tb_n [0:3];
reg  [3:0] tb_on = 4'hF, tb_go = 4'h0;  // tb_go: the first frame boundary since the press has passed
integer ti;
initial for (ti = 0; ti < 4; ti = ti + 1) tb_n[ti] = 0;
always @(posedge clk)
    for (ti = 0; ti < 4; ti = ti + 1)
        if (!tb_btn[ti]) begin tb_n[ti] <= 0; tb_on[ti] <= 1; tb_go[ti] <= 0; end
        else if (tb_frame && !tb_go[ti]) tb_go[ti] <= 1;     // a partial first frame does not count
        else if (tb_frame) begin
            if (tb_n[ti] + 2'd1 >= tb_half) begin tb_n[ti] <= 0; tb_on[ti] <= ~tb_on[ti]; end
            else tb_n[ti] <= tb_n[ti] + 2'd1;
        end
wire [3:0] tb_out = turbo_c == 2'd0 ? 4'h0 : tb_btn & tb_on;
assign {auto_b2, auto_a2, auto_b, auto_a} = tb_out;

// Joypad handling (in the save-state chain: ss_top_i -> joypad_bits ->
// joypad_bits2 -> last_joypad_clock -> NES)
assign ss_top_o = joypad_bits[7];
always @(posedge clk) if (ss_en) {joypad_bits, joypad_bits2, last_joypad_clock} <= {joypad_bits, joypad_bits2, last_joypad_clock, ss_top_i}; else begin
    if (joypad_strobe) begin
        joypad_bits <= {joy1_btns[7:2], joy1_btns[1] | auto_b, joy1_btns[0] | auto_a};;
        joypad_bits2 <= {joy2_btns[7:2], joy2_btns[1] | auto_b2, joy2_btns[0] | auto_a2};
    end
    if (!joypad_clock[0] && last_joypad_clock[0])
        joypad_bits <= {1'b1, joypad_bits[7:1]};
    if (!joypad_clock[1] && last_joypad_clock[1])
        joypad_bits2 <= {1'b1, joypad_bits2[7:1]};
    last_joypad_clock <= joypad_clock;
end
assign joypad1_data[0] = joypad_bits[0];
assign joypad2_data[0] = joypad_bits2[0];

//   usb_btn:      (R L D U START SELECT B A)
// wire [1:0] usb_type, usb_type2;
// wire usb_report, usb_report2;
// usb_hid_host usb_controller (
//     .usbclk(clk_usb), .usbrst_n(sys_resetn),
//     .usb_dm(usbdm), .usb_dp(usbdp),	.typ(usb_type), .report(usb_report), 
//     .game_l(usb_btn[6]), .game_r(usb_btn[7]), .game_u(usb_btn[4]), .game_d(usb_btn[5]), 
//     .game_a(usb_btn[0]), .game_b(usb_btn[1]), .game_x(usb_btn_x), .game_y(usb_btn_y), 
//     .game_sel(usb_btn[2]), .game_sta(usb_btn[3]),
//     // ignore keyboard and mouse input
//     .key_modifiers(), .key1(), .key2(), .key3(), .key4(),
//     .mouse_btn(), .mouse_dx(), .mouse_dy(),
//     .dbg_hid_report()
// );

// `ifndef PRIMER
// usb_hid_host usb_controller2 (
//     .usbclk(clk_usb), .usbrst_n(sys_resetn),
//     .usb_dm(usbdm2), .usb_dp(usbdp2),	.typ(usb_type2), .report(usb_report2), 
//     .game_l(usb_btn2[6]), .game_r(usb_btn2[7]), .game_u(usb_btn2[4]), .game_d(usb_btn2[5]), 
//     .game_a(usb_btn2[0]), .game_b(usb_btn2[1]), .game_x(usb_btn_x2), .game_y(usb_btn_y2), 
//     .game_sel(usb_btn2[2]), .game_sta(usb_btn2[3]),
//     // ignore keyboard and mouse input
//     .key_modifiers(), .key1(), .key2(), .key3(), .key4(),
//     .mouse_btn(), .mouse_dx(), .mouse_dy(),
//     .dbg_hid_report()
// );
// `endif

`endif

// LEDs (active low): 0 heartbeat (NES clock), 1 video PLL lock,
// 2 screen genlocked to the NES, 3 NES running, 4 ROM loading, 5 any pad button
reg [23:0] led_cnt;
always @(posedge clk) led_cnt <= led_cnt + 1;
assign led = ~{|(p1 | p2), loading, ~reset_nes, genlocked, vlock, led_cnt[23]};

endmodule
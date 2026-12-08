// Video timing test for the tangLoaderNES rig (Tang Nano 20K).
//
// Default build: 1024x600@60, the UC-595 panel's native size, on a 57.6 MHz
// pixel clock chosen so the same PLL also gives exactly 48 MHz for the USB
// host:  27 * 32 / 3 = 288 MHz serial clock, /5 = 57.6 MHz pixel,
// CLKOUTD /6 = 48 MHz. Total 1536 x 625 = 960000 pixels -> 60.000 Hz.
// VIDEO_720P build: standard 1280x720@60 (74.25 MHz, 1650 x 750), the
// bring-up fallback. It has no 48 MHz clock.
//
// Screen, top to bottom:
//   first half      eight colour bars
//   next quarter    grey ramp, black to white
//   last quarter    32-pixel grid with a red square bouncing left/right,
//                   and a 64x32 one-pixel checkerboard at the left: if the
//                   display rescales, it shows moire or grey mush there.
//   1-pixel white border around the frame: a missing edge = cropping.
//   green outline: the 4:3 area the NES picture will fill
//                  (800x600 centred, or 960x720 in the 720p build).
// LEDs (active low):
//   LED0  blinks about once a second (pixel clock running)
//   LED1  PLL locked
//   LED2  blinks from the 48 MHz clock (1024x600 build only)
//   LED3  48 MHz measured exactly against the 27 MHz crystal:
//         48,000,000 +-2 cycles per 27,000,000 crystal cycles.
//         This proves the PLL ratio, not the crystal's own accuracy.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module video_test_top (
	input        clk_27,
	output       tmds_clk_p,
	output       tmds_clk_n,
	output [2:0] tmds_d_p,
	output [2:0] tmds_d_n,
	output [5:0] led
);
`ifdef VIDEO_720P
	// 27 * 55 / 4 = 371.25 MHz (VCO 742.5), /5 = 74.25 MHz
	localparam IDIV = 3, FBDIV = 54, ODIV = 2;
	localparam H_ACT = 1280, H_FP = 110, H_SYNC = 40,  H_TOT = 1650;
	localparam V_ACT = 720,  V_FP = 5,   V_SYNC = 5,   V_TOT = 750;
	localparam HS_POS = 1, VS_POS = 1;
	localparam BAR_W = 160;
	localparam RAMP_MUL = 204;		// hc * 204 >> 10: 0..254
	localparam NES_X0 = 160, NES_X1 = 1119, NES_Y0 = 0, NES_Y1 = 719;
`else
	// 27 * 32 / 3 = 288 MHz (VCO 576), /5 = 57.6 MHz
	localparam IDIV = 2, FBDIV = 31, ODIV = 2;
	localparam H_ACT = 1024, H_FP = 160, H_SYNC = 136, H_TOT = 1536;
	localparam V_ACT = 600,  V_FP = 3,   V_SYNC = 6,   V_TOT = 625;
	localparam HS_POS = 0, VS_POS = 1;
	localparam BAR_W = 128;
	localparam RAMP_MUL = 256;		// hc * 256 >> 10: 0..255
	localparam NES_X0 = 112, NES_X1 = 911, NES_Y0 = 0, NES_Y1 = 599;
`endif

	wire sclk, pclk, clk48, lock;
	rPLL #(
		.FCLKIN("27"),
		.DYN_IDIV_SEL("false"), .IDIV_SEL(IDIV),
		.DYN_FBDIV_SEL("false"), .FBDIV_SEL(FBDIV),
		.DYN_ODIV_SEL("false"), .ODIV_SEL(ODIV),
		.PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
		.CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
		.CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
		.CLKFB_SEL("internal"),
		.CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
		.DYN_SDIV_SEL(6), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
		.DEVICE("GW2AR-18C")
	) pll (
		.CLKIN(clk_27), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
		.FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
		.PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0),
		.CLKOUT(sclk), .LOCK(lock), .CLKOUTP(), .CLKOUTD(clk48), .CLKOUTD3()
	);

	CLKDIV #(.DIV_MODE("5"), .GSREN("false")) pdiv (
		.HCLKIN(sclk), .RESETN(lock), .CALIB(1'b0), .CLKOUT(pclk)
	);

	// reset: held until the PLL locks, released synchronously on pclk
	reg [3:0] rst_sr = 4'hf;
	always @(posedge pclk or negedge lock)
		if (!lock) rst_sr <= 4'hf;
		else       rst_sr <= {rst_sr[2:0], 1'b0};
	wire rst = rst_sr[3];

	reg [10:0] hc = 0, vc = 0;
	reg  [7:0] bar_px = 0;
	reg  [2:0] bar = 0;
	reg  [8:0] box_pos = 0;	// in 4-pixel steps
	reg        box_dir = 0;
	wire [10:0] box_x = {box_pos, 2'b00};
	reg  [5:0] frame = 0;
	localparam V_BAR = V_ACT / 2, V_RMP = V_ACT * 3 / 4, V_BOX = V_ACT * 3 / 4 + 48;

	always @(posedge pclk)
		if (rst) begin
			hc <= 0; vc <= 0; bar_px <= 0; bar <= 0;
			box_pos <= 0; box_dir <= 0; frame <= 0;
		end else begin
			if (hc == H_TOT - 1) begin
				hc <= 0;
				bar_px <= 0; bar <= 0;
				if (vc == V_TOT - 1) begin
					vc <= 0;
					frame <= frame + 1'd1;
					if (!box_dir) begin
						if (box_pos == (H_ACT - 32) / 4 - 1) box_dir <= 1;
						else box_pos <= box_pos + 1'd1;
					end else begin
						if (box_pos == 0) box_dir <= 0;
						else box_pos <= box_pos - 1'd1;
					end
				end else
					vc <= vc + 1'd1;
			end else begin
				hc <= hc + 1'd1;
				if (bar_px == BAR_W - 1) begin bar_px <= 0; bar <= bar + 1'd1; end
				else bar_px <= bar_px + 1'd1;
			end
		end

	wire active  = hc < H_ACT && vc < V_ACT;
	wire border  = hc == 0 || hc == H_ACT - 1 || vc == 0 || vc == V_ACT - 1;
	wire nesline = ((hc == NES_X0 || hc == NES_X1) && vc >= NES_Y0 && vc <= NES_Y1) ||
	               ((vc == NES_Y0 + 1 || vc == NES_Y1 - 1) && hc >= NES_X0 && hc <= NES_X1);
	wire [20:0] ramp = hc * RAMP_MUL;
	wire grid    = hc[4:0] == 0 || vc[4:0] == 0;
	wire box     = hc >= box_x && hc < box_x + 32 && vc >= V_BOX && vc < V_BOX + 32;
	wire checker = hc >= 16 && hc < 80 && vc >= V_RMP + 8 && vc < V_RMP + 40;

	reg [23:0] rgb;
	always @(*) begin
		if (border)
			rgb = 24'hffffff;
		else if (nesline)
			rgb = 24'h00ff00;
		else if (vc < V_BAR)
			case (bar)
				3'd0: rgb = 24'hffffff;
				3'd1: rgb = 24'hffff00;
				3'd2: rgb = 24'h00ffff;
				3'd3: rgb = 24'h00ff00;
				3'd4: rgb = 24'hff00ff;
				3'd5: rgb = 24'hff0000;
				3'd6: rgb = 24'h0000ff;
				3'd7: rgb = 24'h000000;
			endcase
		else if (vc < V_RMP)
			rgb = {3{ramp[17:10]}};
		else if (checker)
			rgb = (hc[0] ^ vc[0]) ? 24'hffffff : 24'h000000;
		else if (box)
			rgb = 24'hff2020;
		else if (grid)
			rgb = 24'h808080;
		else
			rgb = 24'h000000;
	end

	reg        de_q = 0, hs_q = 0, vs_q = 0;
	reg [23:0] rgb_q = 0;
	always @(posedge pclk) begin
		de_q  <= active;
		hs_q  <= (hc >= H_ACT + H_FP && hc < H_ACT + H_FP + H_SYNC) ^ !HS_POS;
		vs_q  <= (vc >= V_ACT + V_FP && vc < V_ACT + V_FP + V_SYNC) ^ !VS_POS;
		rgb_q <= active ? rgb : 24'h000000;
	end

	gw_dvi_tx dvi (
		.pclk(pclk), .sclk(sclk), .rst(rst),
		.de(de_q), .hs(hs_q), .vs(vs_q),
		.r(rgb_q[23:16]), .g(rgb_q[15:8]), .b(rgb_q[7:0]),
		.tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
		.tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
	);

`ifdef VIDEO_720P
	wire led48 = 1'b1, led_ok = 1'b1;	// off
`else
	// 48 MHz check. The crystal domain toggles `gate` every 27,000,000
	// cycles (1 s); the 48 MHz domain counts its own cycles between gate
	// edges. Both edges see the same synchroniser delay, so the count is
	// exact to +-1 per edge.
	reg [24:0] c27 = 0;
	reg        gate = 0;
	always @(posedge clk_27)
		if (c27 == 27_000_000 - 1) begin c27 <= 0; gate <= ~gate; end
		else c27 <= c27 + 1'd1;

	reg [2:0]  gate_s = 0;
	reg [25:0] c48 = 0, hb48 = 0;
	reg        ok = 0;
	always @(posedge clk48) begin
		gate_s <= {gate_s[1:0], gate};
		hb48   <= hb48 + 1'd1;
		if (gate_s[2] != gate_s[1]) begin
			ok  <= c48 >= 48_000_000 - 2 && c48 <= 48_000_000 + 2;
			c48 <= 1;
		end else
			c48 <= c48 + 1'd1;
	end
	wire led48 = ~hb48[25], led_ok = ~ok;
`endif

	assign led = {2'b11, led_ok, led48, ~lock, ~frame[5]};
endmodule

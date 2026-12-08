// GW_JTAG user-register test for the Tang Nano 20K (GW2AR-18C).
//
// Checks whether the C3 can talk to user logic over the same four JTAG
// wires tangLoader uses to configure the FPGA.
//
// ER1 (IR 0x42) is a 32-bit data register:
//   Capture-DR loads  last_update + 1
//   Shift-DR   shifts TDI in at bit 31, bit 0 out on TDO
//   Update-DR  stores the shifted-in word in last_update
// So scanning X and then scanning anything reads back X + 1. That proves
// both directions plus the capture and update strobes.
// ER2 (IR 0x43) is a trace reader: capture gives {8'h00, view, 20 bits}
// where view (set from bits [7:4] of the previous ER2 scan's data) picks
// 20 bits of the trace of the last ER1 selection: 0-3 shift_capture,
// 4-7 TDI at TCK rise, 8-11 update, 12 counters, 13-15 TDI at TCK fall.
//
// The GW_JTAG outputs are not on a clock network (apicula PR #578), so they
// are oversampled with a 108 MHz PLL clock instead of clocking logic on
// tck_o. TCK edges are found from the synchronised samples.
//
// LEDs (active low): 0 heartbeat, 1 ER1 selected at least once,
// 2 ER2 selected at least once, 3-5 last_update[2:0].
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module jtag_test_top (
	input        clk_27,
	output [5:0] led,
	// GW_JTAG pad ports: top-level ports with these exact names and no
	// .cst entry; the toolchain ties them to the dedicated JTAG pins.
	// Left unconnected, synthesis ties them to 0 (first attempt).
	input        tck_pad_i,
	input        tms_pad_i,
	input        tdi_pad_i,
	output       tdo_pad_o
);
	wire clk, lock;
	// 27 * 4 = 108 MHz (VCO 864)
	rPLL #(
		.FCLKIN("27"),
		.DYN_IDIV_SEL("false"), .IDIV_SEL(0),
		.DYN_FBDIV_SEL("false"), .FBDIV_SEL(3),
		.DYN_ODIV_SEL("false"), .ODIV_SEL(8),
		.PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
		.CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
		.CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
		.CLKFB_SEL("internal"),
		.CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
		.DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
		.DEVICE("GW2AR-18C")
	) pll (
		.CLKIN(clk_27), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
		.FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
		.PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0),
		.CLKOUT(clk), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3()
	);

	wire j_tck, j_tdi, j_rst, j_rti1, j_rti2, j_sc, j_upd, j_pause, j_en1, j_en2;
	wire tdo1, tdo2;
	GW_JTAG jtag (
		.tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
		.tck_o(j_tck), .tdi_o(j_tdi), .test_logic_reset_o(j_rst),
		.run_test_idle_er1_o(j_rti1), .run_test_idle_er2_o(j_rti2),
		.shift_dr_capture_dr_o(j_sc), .update_dr_o(j_upd), .pause_dr_o(j_pause),
		.enable_er1_o(j_en1), .enable_er2_o(j_en2),
		.tdo_er1_i(tdo1), .tdo_er2_i(tdo2)
	);

	// synchronise: {tck, tdi, sc, upd, en1, en2, rst}
	reg [6:0] s1 = 0, s2 = 0;
	always @(posedge clk) begin
		s1 <= {j_tck, j_tdi, j_sc, j_upd, j_en1, j_en2, j_rst};
		s2 <= s1;
	end
	wire tck_raw = s2[6];
	wire tdi = s2[5], sc = s2[4], upd = s2[3], en1 = s2[2], en2 = s2[1], trst = s2[0];

	// TCK filter: a level counts only after 8 equal samples (74 ns), so a
	// slow or ringing edge gives one event. tangLoader's TCK phases are us.
	reg [2:0] tcnt = 0;
	reg       tck = 0;
	reg       rise = 0, fall = 0;
	always @(posedge clk) begin
		rise <= 0; fall <= 0;
		if (tck_raw == tck) tcnt <= 0;
		else if (tcnt == 3'd7) begin
			tck <= tck_raw; tcnt <= 0;
			rise <= tck_raw; fall <= !tck_raw;
		end else tcnt <= tcnt + 1'd1;
	end

	// Measured on the board (trace build, 2026-11-22):
	//   shift_dr_capture_dr_o is high only in Shift-DR (not in Capture-DR),
	//   update_dr_o is high in Update-DR, tdi_o has no TCK lag,
	//   test_logic_reset_o reads 1 all the time (LiteX), so it is unused.
	// The state outputs change at TCK rising edges, so they are read at the
	// falling edge. GW_JTAG takes tdo_erN_i around the falling edge, so the
	// register must not change near it:
	//   - while idle the register holds the capture value (no Capture-DR
	//     strobe is visible, so it is preloaded),
	//   - it shifts at the rising edges made in Shift-DR (state latched at the
	//     previous falling edge), TDI sampled then,
	//   - Update-DR (falling edge) stores it; until then it is held.
	reg        sc_q = 0, upd_q = 0, en1_q = 0, busy1 = 0, busy2 = 0;
	reg [31:0] dr1 = 0, dr2 = 0, last_update = 0;
	reg        seen1 = 0, seen2 = 0;
	reg [7:0]  n_rise = 0, n_sc = 0, n_upd = 0;
	reg [79:0] h_sc = 0, h_tdi = 0, h_upd = 0, h_tdif = 0;
	reg [3:0]  view = 0;
	function [19:0] part(input [79:0] h, input [1:0] i);
		part = h >> (i * 20);
	endfunction
	reg [19:0] vdata;
	always @(*)
		case (view[3:2])
		2'd0: vdata = part(h_sc, view[1:0]);
		2'd1: vdata = part(h_tdi, view[1:0]);
		2'd2: vdata = part(h_upd, view[1:0]);
		default: vdata = view[1:0] == 0 ? {n_rise[3:0], n_sc, n_upd} : part(h_tdif, view[1:0]);
		endcase
	always @(posedge clk) begin
		if (en1) seen1 <= 1;
		if (en2) seen2 <= 1;
		en1_q <= en1;
		if (en1 && !en1_q) begin
			h_sc <= 0; h_tdi <= 0; h_upd <= 0; h_tdif <= 0;
		end
		if (!busy1) dr1 <= last_update + 1'd1;
		if (!busy2) dr2 <= {8'h00, view, vdata};
		if (rise) begin
			if (en1) n_rise <= n_rise + 1'd1;
			if (sc_q && en1) begin dr1 <= {tdi, dr1[31:1]}; busy1 <= 1; end
			if (sc_q && en2) begin dr2 <= {tdi, dr2[31:1]}; busy2 <= 1; end
		end
		if (fall) begin
			sc_q  <= sc;
			upd_q <= upd;
			if (en1) begin
				h_sc   <= {h_sc[78:0], sc};
				h_upd  <= {h_upd[78:0], upd};
				h_tdi  <= {h_tdi[78:0], tdi};
				h_tdif <= {h_tdif[78:0], tdi};
			end
			if (en1 && sc) n_sc <= n_sc + 1'd1;
			if (upd && !upd_q) begin
				if (en1) begin last_update <= dr1; n_upd <= n_upd + 1'd1; end
				if (en2) view <= dr2[7:4];
				busy1 <= 0; busy2 <= 0;
			end
			if (!en1) busy1 <= 0;
			if (!en2) busy2 <= 0;
		end
	end
	assign tdo1 = dr1[0];
	assign tdo2 = dr2[0];

	reg [25:0] hb = 0;
	always @(posedge clk) hb <= hb + 1'd1;

	assign led = ~{last_update[2:0], seen2, seen1, hb[25] & lock};
endmodule

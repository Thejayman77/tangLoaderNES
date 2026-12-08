// Simulation stand-in for gw_dvi_tx: exposes the pixel stream instead of
// serialising it (the real one is board-proven).
module gw_dvi_tx (
	input pclk, input sclk, input rst, input de, input hs, input vs,
	input [7:0] r, input [7:0] g, input [7:0] b,
	output tmds_clk_p, output tmds_clk_n, output [2:0] tmds_d_p, output [2:0] tmds_d_n
);
	assign tmds_clk_p = 0; assign tmds_clk_n = 0; assign tmds_d_p = 0; assign tmds_d_n = 0;
endmodule

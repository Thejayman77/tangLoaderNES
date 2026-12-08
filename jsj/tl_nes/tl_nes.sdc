// tangLoaderNES, Tang Nano 20K.
create_clock -name sys_clk -period 37.04 [get_nets {sys_clk}]        // 27 MHz

// NES clocks (from NESTang's src/nano20k/nestang.sdc)
create_clock -name fclk -period 15.43 [get_nets {fclk}]              // 64.8 MHz SDRAM
create_generated_clock -name clk -source [get_nets {fclk}] -divide_by 3 [get_nets {clk}]   // 21.6 MHz
// NES/iosys to SDRAM, 3 fclk cycles
set_multicycle_path 3 -end -setup -from [get_clocks {clk}] -to [get_clocks {fclk}]
set_multicycle_path 2 -end -hold -from [get_clocks {clk}] -to [get_clocks {fclk}]
// SDRAM to NES/iosys, 2 fclk cycles
set_multicycle_path 2 -start -setup -from [get_clocks {fclk}] -to [get_clocks {clk}]
set_multicycle_path 1 -start -hold -from [get_clocks {fclk}] -to [get_clocks {clk}]

// Video clocks: 288 MHz serial, 57.6 MHz pixel, 48 MHz USB/I2S (one PLL)
create_clock -name hclk5 -period 3.472 [get_nets {hclk5}]
create_generated_clock -name hclk -source [get_nets {hclk5}] -divide_by 5 [get_nets {hclk}]
create_clock -name clk48 -period 20.833 [get_nets {clk48}]

// The NES (incl. the tangLoader shell on fclk), video, audio and USB (clk48)
// domains only meet through synchronisers, handshakes (tl_stream_cdc,
// tl_usb_port), the frame buffer, and quasi-static settings.
set_clock_groups -asynchronous -group [get_clocks {clk fclk}] -group [get_clocks {hclk hclk5}] -group [get_clocks {clk48}] -group [get_clocks {sys_clk}]

// Serialiser RESET is released once after lock (see jsj/rtl/gw_dvi_tx.v)
set_false_path -to [get_pins {u_video/dvi/ch*.ser10/RESET}]

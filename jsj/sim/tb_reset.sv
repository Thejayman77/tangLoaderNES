`timescale 1ns/1ps
module tb;
 reg clk27=0,clk=0,fclk=0,hclk=0,clk48=0;
 reg run_clocks=1,nlock_i=0,vlock=0;
 always #18.5185 clk27=~clk27;
 always #23.148 if(run_clocks) clk=~clk; else clk=0;
 always #7.716 if(run_clocks) fclk=~fclk; else fclk=0;
 always #8.681 if(run_clocks) hclk=~hclk; else hclk=0;
 always #10.4165 if(run_clocks) clk48=~clk48; else clk48=0;
 `include "reset_under_test.vh"
 assign nlock=nlock_i;
 task check_asserted;
  begin #1; if({rst_c,rst_f,rst_h,rst48}!==4'b1111 || clocks_ready) $fatal(1,"resets not asserted");end
 endtask
 task wait_qualified;
  begin
   #1990000;if(clocks_ready) $fatal(1,"qualified before 2ms");
   wait(clocks_ready);wait(!rst_c&&!rst_f&&!rst_h&&!rst48);
  end
 endtask
 initial begin
  #20;check_asserted();vlock=1;#2100000;check_asserted();
  nlock_i=1;wait_qualified();
  // Either PLL losing lock must asynchronously reset every domain.
  #3;nlock_i=0;check_asserted();#2;nlock_i=1;wait_qualified();
  #3;vlock=0;check_asserted();#2;vlock=1;wait_qualified();
  run_clocks=0;#100;vlock=0;check_asserted();vlock=1;
  #2100000;
  if({rst_c,rst_f,rst_h,rst48}!==4'b1111) $fatal(1,"released with stopped clocks");
  run_clocks=1;wait(!rst_c&&!rst_f&&!rst_h&&!rst48);
  $display("PASS: NES top reset wiring, both PLLs, 2ms qualification, lock glitches, stopped domains");$finish;
 end
 initial begin #16000000;$fatal(1,"timeout");end
endmodule

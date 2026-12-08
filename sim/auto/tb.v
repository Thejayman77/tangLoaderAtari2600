`timescale 1ns/1ps
module tb;
 reg clk=0; always #5 clk=~clk;
 reg rst=1,clr=0,tick=0,hbl=0,vsyn=0,vbl=1;
 reg [3:0] vpos=0;
 wire [8:0] wstart;
 a26_video dut(.clk(clk),.rst(rst),.clr(clr),.resync(1'b0),
  .pv_engaged(1'b0),.creg_req(1'b0),.creg_we(1'b0),.creg_addr(16'd0),.creg_wdata(8'd0),
  .st_wr(1'b0),.st_addr(24'd0),.st_data(8'd0),.tick(tick),.hsyn(1'b0),.vsyn(vsyn),.hbl(hbl),.vbl(vbl),
  .colu(7'd0),.vpos(vpos),.hx(11'd0),.vy(10'd0),.vid_opt(4'd0),.dbg_wstart(wstart));
 // Exercise the real line/span detector. One sampled visible pixel per line
 // is enough; memory/scaling correctness is covered by the full video tests.
 task frame(input integer lo,hi,n);
  integer l;
  begin
   tick=1;
   for(l=0;l<n;l=l+1) begin
    if(l!=0) begin hbl=1; @(negedge clk); end
    hbl=0; vbl=l<lo || l>=hi; @(negedge clk);
   end
   hbl=1;vbl=1;@(negedge clk);
   vsyn=1;@(negedge clk);vsyn=0;hbl=0;tick=0;
   repeat(4) @(negedge clk);
  end
 endtask
 task expect_start(input integer wanted);
  if(wstart!==wanted) $fatal(1,"origin %0d, expected %0d (span %0d..%0d stable %0d)",wstart,wanted,dut.pvb0,dut.pvb1,dut.stable);
 endtask
 task clear;
  begin clr=1;@(negedge clk);clr=0;repeat(3) @(negedge clk);end
 endtask
 integer i;
 initial begin
  repeat(4) @(negedge clk);rst=0;clear();
  frame(44,236,262);expect_start(16);
  frame(44,236,262);expect_start(16);
  frame(44,236,262);expect_start(20);
  frame(46,238,262);frame(46,238,262);expect_start(20);
  frame(44,236,262);expect_start(20);
  for(i=0;i<30;i=i+1) frame(46,238,262);
  expect_start(20);frame(46,238,262);expect_start(22);
  clear();
  frame(44,236,262);frame(44,236,262);
  frame(44,90,100); // invalid short frame breaks initial confirmation
  frame(44,236,262);expect_start(16);
  frame(44,236,262);expect_start(16);
  frame(44,236,262);expect_start(20);
  clear();
  for(i=0;i<10;i=i+1) begin frame(44,236,262);frame(46,238,262);end
  expect_start(16);
  vpos=1;repeat(4) frame(44,236,262);expect_start(16);
  vpos=0;frame(44,236,262);expect_start(20);
  $display("PASS: initial three-frame qualification, invalid/alternating spans, later hysteresis, Std/Auto");$finish;
 end
 initial begin #10000000;$fatal(1,"timeout");end
endmodule

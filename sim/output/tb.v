`timescale 1ns/1ps
module tb;
reg pclk=0; always #5 pclk=~pclk;
reg [10:0] hx=0; reg [9:0] vy=0;
`include "timing.vh"
reg pause=0, freeze=0, hold=0;
wire due, ce;
a26_clock m (.clk(pclk),.rst(1'b0),.hold(hold),.can_run(1'b1),
 .pause(pause),.freeze(freeze),.realign(1'b0),.frame_evt(1'b0),
 .hx(hx),.vy(vy),.due(due),.ce(ce),.tick(),.mreset(),.clr(),.running(),.aligned());
integer x,y,f,edges=0,spacing=0,seen=0;
reg oldvs=0,oldhs=1;
initial begin
 // Acquire the first full frame after VS; the monitor model then counts
 // solely from the output's first active pixel, not the DUT's counters.
 wait(vs_d[7]); wait(!vs_d[7]);
 @(negedge pclk); while(!de_d[7]) @(negedge pclk);
 for(f=0;f<3;f=f+1) begin
  edges=0;
  for(y=0;y<640;y=y+1) for(x=0;x<1502;x=x+1) begin
   if(de_d[7] !== (x<1024 && y<600)) $fatal(1,"DE mismatch %0d,%0d",x,y);
   if(hs_d[7] !== !(x>=1184 && x<1320)) $fatal(1,"HS mismatch %0d,%0d",x,y);
   if(vs_d[7] !== ((y>602 || (y==602 && x>=1184)) && (y<608 || (y==608 && x<1184)))) $fatal(1,"VS mismatch %0d,%0d",x,y);
   if(vs_d[7]!=oldvs && !(oldhs && !hs_d[7])) $fatal(1,"VS not on HS leading edge");
   oldvs=vs_d[7];oldhs=hs_d[7];spacing=spacing+1;
   if(due) begin
    edges=edges+1;
    if(seen && (spacing<16 || spacing>17)) $fatal(1,"machine edge interval %0d",spacing);
    spacing=0;seen=1;
   end
   // The free-running ratio must survive hold, pause and freeze.
   if(x==100 && y==20) hold=1;
   if(x==100 && y==25) hold=0;
   if(x==100 && y==100) pause=1;
   if(x==100 && y==200) pause=0;
   if(x==100 && y==300) freeze=1;
   if(x==100 && y==400) freeze=0;
   @(negedge pclk);
  end
  if(edges!=59736) $fatal(1,"machine edges per frame %0d",edges);
 end
 $display("PASS: 3 complete 1502x640 frames, 1024x600 DE, aligned sync, 59736 machine edges/frame at intervals 16/17 through hold/pause/freeze");
 $finish;
end
endmodule

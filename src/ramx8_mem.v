// The machine's RAMs (upstream ramx8, A6532.vhd) as a dual-clock block RAM,
// for the FPGA build. sim/ramx8_mem.vhd is the same behaviour for simulation.
// Port A: the machine's (when cea: wea writes, else reads into qa).
// Port B: the save-state session's (web writes, else reads into qb).
// A write leaves that port's output as it was (Gowin "normal" mode).
//
// Gowin's DPB primitive, instantiated: written as a behavioural RAM with
// both ports writing, Gowin's synthesis infers a DPB in read-before-write
// mode, which its place and route refuses (docs/STATES.md 11.1a).
module ramx8_mem #(parameter AW = 7) (
	input clka, input cea, input wea, input [AW-1:0] aa, input [7:0] da, output [7:0] qa,
	input clkb, input web, input [AW-1:0] ab, input [7:0] db, output [7:0] qb);
	wire [15:0] doa, dob;
	wire [10:0] a11 = aa, b11 = ab;    // 2K x 8; a smaller RAM uses the bottom
	DPB #(.READ_MODE0(1'b0), .READ_MODE1(1'b0), .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00),
	      .BIT_WIDTH_0(8), .BIT_WIDTH_1(8), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000), .RESET_MODE("SYNC"))
	mem (.DOA(doa), .DOB(dob), .DIA({8'd0, da}), .DIB({8'd0, db}), .BLKSELA(3'b000), .BLKSELB(3'b000),
	     .ADA({a11, 3'b000}), .ADB({b11, 3'b000}), .WREA(wea), .WREB(web),
	     .CLKA(clka), .CLKB(clkb), .CEA(cea), .CEB(1'b1), .OCEA(1'b1), .OCEB(1'b1), .RESETA(1'b0), .RESETB(1'b0));
	assign qa = doa[7:0];
	assign qb = dob[7:0];
endmodule

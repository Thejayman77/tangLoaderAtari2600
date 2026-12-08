// a26_blend: the scaler's four colour indexes and two weights (a26_video)
// into one RGB pixel, 3 clocks later.
//
//   top = a x (4 - h) + b x h         (this row, next column's share h / 4)
//   bot = c x (4 - h) + d x h         (the next row, the same)
//   rgb = v ? (top + bot) / 8 : top / 4
//
// h = 0 and v = 0 is a plain palette lookup. The palette is in LUTs: four
// reads a clock, no block RAM.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_blend #(
	parameter PALETTE = ""
) (
	input             clk,
	input      [6:0]  a, b, c, d,
	input      [1:0]  h,
	input             v,
	input             on,
	output reg [23:0] rgb = 0,
	output reg        rgb_on = 0
);
	reg [23:0] pal [0:127] /* synthesis syn_romstyle = "distributed_rom" */;
	initial $readmemh(PALETTE, pal);

	// 1: look up
	reg [23:0] ra = 0, rb = 0, rc = 0, rd = 0; reg [1:0] h1 = 0; reg v1 = 0, on1 = 0;
	always @(posedge clk) begin
		ra <= pal[a]; rb <= pal[b]; rc <= pal[c]; rd <= pal[d]; h1 <= h; v1 <= v; on1 <= on;
	end
	// 2: each row's horizontal mix, x 4 (10 bits a channel)
	function [9:0] hmix(input [7:0] p, input [7:0] q, input [1:0] w);
		hmix = {2'b0, p} * (3'd4 - w) + {2'b0, q} * w;
	endfunction
	reg [29:0] top = 0, bot = 0; reg v2 = 0, on2 = 0;
	always @(posedge clk) begin
		top <= {hmix(ra[23:16], rb[23:16], h1), hmix(ra[15:8], rb[15:8], h1), hmix(ra[7:0], rb[7:0], h1)};
		bot <= {hmix(rc[23:16], rd[23:16], h1), hmix(rc[15:8], rd[15:8], h1), hmix(rc[7:0], rd[7:0], h1)};
		v2 <= v1; on2 <= on1;
	end
	// 3: the rows
	function [7:0] vmix(input [9:0] t, input [9:0] u, input vv);
		reg [10:0] s;
		begin
			s = {1'b0, t} + {1'b0, u};
			vmix = vv ? s[10:3] : t[9:2];
		end
	endfunction
	always @(posedge clk) begin
		rgb <= {vmix(top[29:20], bot[29:20], v2), vmix(top[19:10], bot[19:10], v2), vmix(top[9:0], bot[9:0], v2)};
		rgb_on <= on2;
	end
endmodule

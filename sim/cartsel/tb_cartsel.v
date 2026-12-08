// a26_cartsel against a table written apart from it: every Cart type and
// Cart RAM value, the detector's codes, and file sizes at and around each
// type's limits. SIM_DEFS=-DFORCE_FAIL must make it fail.
`timescale 1ns/1ps
module tb;
	reg [4:0] det_bs; reg det_sc; reg [31:0] len; reg [3:0] o_type, o_ram;
	wire [4:0] bs; wire sc; wire [1:0] reason; wire [3:0] msg;
	a26_cartsel dut (.det_bs(det_bs), .det_sc(det_sc), .media_len(len), .o_type(o_type), .o_ram(o_ram),
		.bs(bs), .sc(sc), .reason(reason), .msg(msg));
	// Cart type value -> detector code, min and max size: the bytes upstream
	// A2601top's rom_a reaches for the type (no mirroring), docs/CARTRIDGE.md
	integer code [0:15], mn [0:15], mx [0:15];
	initial begin
		code[1]=0;  mn[1]=4096;  mx[1]=4096;   // 4K: cpu_a(11:0)
		code[2]=10; mn[2]=2048;  mx[2]=2048;   // 2K: cpu_a(10:0)
		code[3]=1;  mn[3]=8192;  mx[3]=8192;   // F8: 2 banks of 4K
		code[4]=2;  mn[4]=16384; mx[4]=16384;  // F6: 4 banks
		code[5]=6;  mn[5]=32768; mx[5]=32768;  // F4: 8 banks
		code[6]=3;  mn[6]=8192;  mx[6]=8192;   // FE: 2 banks
		code[7]=4;  mn[7]=8192;  mx[7]=8192;   // E0: 8 slices of 1K
		code[8]=5;  mn[8]=8192;  mx[8]=8192;   // 3F: 4 banks of 2K, the last fixed
		code[9]=7;  mn[9]=10240; mx[9]=10496;  // DPC: 8K program + 2K display (+256)
		code[10]=8; mn[10]=12288; mx[10]=12288; // FA: 3 banks
		code[11]=9; mn[11]=2048; mx[11]=4096;  // CV: 2K read; 4K images exist
		code[12]=11; mn[12]=8192; mx[12]=8192; // UA: 2 banks
		code[13]=12; mn[13]=16384; mx[13]=16384; // E7: 8 banks of 2K, the last fixed
		code[14]=13; mn[14]=65536; mx[14]=65536; // F0: 16 banks
		code[15]=14; mn[15]=65536; mx[15]=65536; // 32in1: 32 banks of 2K
	end
	integer errors = 0, checks = 0;
	task check(input [4:0] w_bs, input w_sc, input [1:0] w_reason, input [3:0] w_msg);
		begin
			#1 checks = checks + 1;
			if (bs !== w_bs || sc !== w_sc || reason !== w_reason || msg !== w_msg) begin
				errors = errors + 1;
				if (errors < 20) $display("ERROR type %0d ram %0d det %0d sc %0d len %0d: got bs %0d sc %0d reason %0d msg %0d, want %0d %0d %0d %0d",
					o_type, o_ram, det_bs, det_sc, len, bs, sc, reason, msg, w_bs, w_sc, w_reason, w_msg);
			end
		end
	endtask
	integer t, r, d, s, k, wl;
	integer sizes [0:23];
	reg w_sc;
	initial begin
		sizes[0]=0; sizes[1]=1; sizes[2]=2047; sizes[3]=2048; sizes[4]=2049; sizes[5]=4095; sizes[6]=4096; sizes[7]=4097;
		sizes[8]=8191; sizes[9]=8192; sizes[10]=8193; sizes[11]=10239; sizes[12]=10240; sizes[13]=10496; sizes[14]=10497;
		sizes[15]=12287; sizes[16]=12288; sizes[17]=16383; sizes[18]=16384; sizes[19]=32767; sizes[20]=32768;
		sizes[21]=65535; sizes[22]=65536; sizes[23]=65537;
		for (t = 0; t < 16; t = t + 1)
		for (r = 0; r < 4; r = r + 1)
		for (d = 0; d < 23; d = d + 1)
		for (s = 0; s < 24; s = s + 1)
		for (k = 0; k < 2; k = k + 1) begin
			o_type = t; o_ram = r; det_bs = d; det_sc = k; len = sizes[s];
			w_sc = r == 1 ? 1 : r == 2 ? 0 : k;
			if (len == 0)                check(t ? code[t] : d, w_sc, 1, 1);
			else if (len > 65536)        check(t ? code[t] : d, w_sc, 2, 2);
			else if (t) begin
				if (len < mn[t] || len > mx[t]) check(code[t], w_sc, 2, 12);
				else                             check(code[t], w_sc, 0, 0);
			end
			else if (d == 5 && len > 8192) check(5, w_sc, 2, 3);
			else if (d >= 15)                check(d, w_sc, 3, 4 + d - 15);
			else                             check(d, w_sc, 0, 0);
		end
`ifdef FORCE_FAIL
		o_type = 3; o_ram = 0; det_bs = 0; det_sc = 0; len = 4096; check(1, 0, 0, 0); // F8 on a 4K file must not run
`endif
		$display("%0d checks, %0d errors", checks, errors);
		if (errors == 0) $display("PASS");
		$finish;
	end
endmodule

// a26_cartsel: the cartridge type and Superchip RAM the machine is told, and
// whether the file can run (docs/CARTRIDGE.md "Per-game options", "Failure
// messages from the core"). Combinational; a2600_top latches it at release.
//
// o_type (per-game option Cart type): 0 Auto (the detector's), 1-15 a type
// the core runs, in the descriptor's order (4K 2K F8 F6 F4 FE E0 3F DPC FA CV
// UA E7 F0 32in1), as the detector's code. o_ram (Cart RAM): 0 Auto, 1 On,
// 2 Off. An override does not switch checking off: a file that does not
// fill the chosen type's banks (or is larger than it) is refused (message
// 12, which the register read completes with the type's name).
//
// reason: 0 runs, 1 no length, 2 too large / wrong size, 3 type not supported.
// msg: the failure message id (src/a26_msg.hex, tools/gen_tables.py).
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_cartsel (
	input      [4:0]  det_bs,
	input             det_sc,
	input      [31:0] media_len,
	input      [3:0]  o_type,
	input      [3:0]  o_ram,
	output     [4:0]  bs,
	output            sc,
	output     [1:0]  reason,
	output     [3:0]  msg
);
	reg  [4:0] ov_bs;
	always @* case (o_type)
		4'd1: ov_bs = 5'd0;   4'd2: ov_bs = 5'd10;  4'd3: ov_bs = 5'd1;   4'd4: ov_bs = 5'd2;   // 4K 2K F8 F6
		4'd5: ov_bs = 5'd6;   4'd6: ov_bs = 5'd3;   4'd7: ov_bs = 5'd4;   4'd8: ov_bs = 5'd5;   // F4 FE E0 3F
		4'd9: ov_bs = 5'd7;   4'd10: ov_bs = 5'd8;  4'd11: ov_bs = 5'd9;  4'd12: ov_bs = 5'd11; // DPC FA CV UA
		4'd13: ov_bs = 5'd12; 4'd14: ov_bs = 5'd13; default: ov_bs = 5'd14;                    // E7 F0 32in1
	endcase
	wire ov = o_type != 4'd0;
	assign bs = ov ? ov_bs : det_bs;
	assign sc = o_ram == 4'd1 ? 1'b1 : o_ram == 4'd2 ? 1'b0 : det_sc;
	// the file sizes each type takes: the whole span the machine addresses for
	// it (upstream A2601top rom_a), since nothing mirrors a short image and
	// the bytes past the file's end are the last game's. Only CV (2K read,
	// 4K images exist) and DPC (8K program + 2K display, +256) take a range.
	reg [16:0] sz_min, sz_max;
	always @* begin
		case (bs)
			5'd0:                    begin sz_min = 17'd4096;  sz_max = 17'd4096;  end // 4K
			5'd10:                   begin sz_min = 17'd2048;  sz_max = 17'd2048;  end // 2K
			5'd9:                    begin sz_min = 17'd2048;  sz_max = 17'd4096;  end // CV
			5'd1, 5'd3, 5'd4, 5'd5, 5'd11:
			                         begin sz_min = 17'd8192;  sz_max = 17'd8192;  end // F8, FE, E0, 3F, UA
			5'd7:                    begin sz_min = 17'd10240; sz_max = 17'd10496; end // DPC (Pitfall II)
			5'd8:                    begin sz_min = 17'd12288; sz_max = 17'd12288; end // FA
			5'd2, 5'd12:             begin sz_min = 17'd16384; sz_max = 17'd16384; end // F6, E7
			5'd6:                    begin sz_min = 17'd32768; sz_max = 17'd32768; end // F4
			default:                 begin sz_min = 17'd65536; sz_max = 17'd65536; end // F0, 32in1
		endcase
	end
	wire big     = media_len > 32'd65536;
	wire unsup   = !ov && det_bs >= 5'd15;                        // AR, 3E, SB, WD, EF, DPC+, CTY, CDF (detected only)
	wire big3f   = !ov && det_bs == 5'd5 && media_len > 32'd8192;
	wire misfit  = ov && media_len != 0 && !big && (media_len[16:0] < sz_min || media_len[16:0] > sz_max);
	assign reason = media_len == 0 ? 2'd1 : (big || big3f || misfit) ? 2'd2 : unsup ? 2'd3 : 2'd0;
	assign msg = media_len == 0 ? 4'd1 : big ? 4'd2 : misfit ? 4'd12 : big3f ? 4'd3 : unsup ? 4'd4 + (det_bs[3:0] - 4'd15) : 4'd0;
endmodule

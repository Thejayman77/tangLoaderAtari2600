// a26_audio: the TIA's sound into tl_audio_out (docs/VIDEO.md "Sound").
//
// The two channel levels (4 bits each) are summed and accumulated on every
// pixel clock: a box filter over each output sample's period (about 1229
// pixel clocks at 46.875 kHz). tl_audio_out asks for each sample with
// frame_start (clk48); the request crosses as a toggle, the pixel-clock side
// latches the scaled sum into `held` and toggles back, and clk48 copies
// `held` only after seeing that toggle through two flip-flops, so the 16 bits
// never change while they are copied.
//
// While the machine is paused its levels stand still and the filter keeps
// producing them: no step at either edge.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_audio (
	input             clk,            // pixel clock
	input      [3:0]  aud0, aud1,     // machine outputs (settled between machine edges)
	input             clk48,
	input             frame_start,    // tl_audio_out asks for the next sample (clk48)
	output reg [15:0] sample = 0      // clk48
);
	// pixel clock side
	reg  [4:0]  mix = 0;
	reg  [15:0] acc = 0;              // up to 30 x 1229 = 36,870
	reg  [15:0] held = 0;
	reg  [2:0]  req_s = 0; reg ack_t = 0;
	reg         req48 = 0;               // clk48 side, declared here for the synchroniser
	always @(posedge clk) begin
		mix <= aud0 + aud1;
		req_s <= {req_s[1:0], req48};
		if (req_s[2] != req_s[1]) begin
			// x 27/32: a full-scale sum (30 x 1229) becomes 31,109
			held <= ({acc, 5'd0} - {acc, 2'd0} - acc) >> 5;   // acc x 27 / 32
			acc <= {11'd0, mix};
			ack_t <= ~ack_t;
		end else acc <= acc + mix;
	end
	// clk48 side
	reg [2:0] ack_s = 0;
	always @(posedge clk48) begin
		if (frame_start) req48 <= ~req48;
		ack_s <= {ack_s[1:0], ack_t};
		if (ack_s[2] != ack_s[1]) sample <= held;
	end
endmodule

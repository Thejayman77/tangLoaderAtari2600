// a26_switches: Start -> Game Reset, Select -> Game Select (docs/CARTRIDGE.md
// "Controls and the console's switches").
//
// Select + Start held together is the platform hotkey (tl_hotkeys), so a
// press is not passed on at once:
//   - the first press opens a window of T clocks (100 ms); every press in it
//     is latched, so a tap shorter than the window is delivered, late;
//   - if both buttons are down together at any point before delivery ends,
//     nothing (more) is delivered until both are up;
//   - at the window's end each latched button is delivered for as long as it
//     is held, and for T clocks at least, so the game sees a short tap;
//   - a press that arrives during a delivery (the other button, or the same
//     one pressed again) is latched and opens a new window when it ends.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_switches #(
	parameter T = 23'd5_760_000           // 100 ms of the pixel clock
) (
	input      clk,
	input      st, se,                    // Start, Select (any pad; blocked pads read 0)
	output     game_reset, game_select
);
	localparam IDLE = 2'd0, WAIT = 2'd1, DLV = 2'd2, SUP = 2'd3;
	reg [1:0]  s = IDLE;
	reg [22:0] t = 0;
	reg        p_st = 0, p_se = 0;        // latched for this delivery
	reg        r_st = 0, r_se = 0;        // released since delivery began
	reg        l_st = 0, l_se = 0;        // pressed during the delivery: next window
	reg        st_q = 0, se_q = 0;
	wire       on_st = p_st && ((st && !r_st) || t != T);
	wire       on_se = p_se && ((se && !r_se) || t != T);
	assign game_reset  = s == DLV && on_st;
	assign game_select = s == DLV && on_se;
	always @(posedge clk) begin
		st_q <= st; se_q <= se;
		case (s)
		IDLE: begin
			t <= 0; p_st <= st; p_se <= se; r_st <= 0; r_se <= 0; l_st <= 0; l_se <= 0;
			if (st && se) s <= SUP;
			else if (st || se) s <= WAIT;
		end
		WAIT: begin
			p_st <= p_st | st; p_se <= p_se | se;
			if (st && se) s <= SUP;
			else if (t == T) begin s <= DLV; t <= 0; end
			else t <= t + 1'd1;
		end
		DLV: begin
			if (t != T) t <= t + 1'd1;
			if (!st) r_st <= 1;
			if (!se) r_se <= 1;
			// a new press: the other button, or this one again after release
			if (st && !st_q && (!p_st || r_st)) l_st <= 1;
			if (se && !se_q && (!p_se || r_se)) l_se <= 1;
			if (st && se) s <= SUP;
			else if (!on_st && !on_se) begin
				t <= 0; r_st <= 0; r_se <= 0; l_st <= 0; l_se <= 0;
				p_st <= l_st | (st && !st_q); p_se <= l_se | (se && !se_q);
				s <= (l_st | l_se | (st && !st_q) | (se && !se_q)) ? WAIT : IDLE;
			end
		end
		SUP: if (!st && !se) s <= IDLE;
		endcase
	end
endmodule

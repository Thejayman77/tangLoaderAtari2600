// a26_clock: the machine clock enable and the machine's reset sequence
// (docs/VIDEO.md "The machine clock, locked to the screen", "Reset needs the
// clock running", "Phase and latency").
//
// - Ratio counter: 59,736 machine edges (228 x 262 colour clocks) per screen
//   frame of 1502 x 640 pixel clocks: add 7,467 per pixel clock, wrap at
//   120,160. It never stops, so the edge pattern keeps its place against the
//   screen through pauses and holds.
// - ce goes to the DQCE that gates the pixel clock into the machine clock;
//   the machine's edge comes on the pixel clock after ce. tick is high one
//   pixel clock after that edge, when the machine's outputs have settled.
// - Reset: hold rising runs 64 machine clocks with reset asserted, then stops
//   the clock (the file loads); release with can_run runs 64 more with reset,
//   then lets the machine go. Pause only gates the clock while running.
// - Alignment, once per release: at the first valid frame end, the clock is
//   held until the screen reaches ALIGN_LINE, which is about 8 TIA lines (20 screen
//   lines) before the swap at line 600.
// - Save states (docs/STATES.md 11.1): freeze stops normal clocking while a
//   state session is engaged or a load has left the machine invalid; the
//   engine passes its burst edges through `due` (the ratio counter's edge,
//   with ce's timing). realign (a committed load) reruns the alignment.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_clock #(
	parameter [18:0] INC = 19'd7467,
	parameter [18:0] MOD = 19'd120160,
	parameter [9:0]  ALIGN_LINE = 10'd580,
	parameter [6:0]  RST_EDGES = 7'd64
) (
	input            clk,
	input            rst,
	input            hold,           // core_ctrl[0]
	input            can_run,        // decided at release (valid on the falling edge of hold)
	input            pause,          // core_ctrl[1]
	input            freeze,         // a26_machine: state session or invalid machine
	input            realign,        // a26_machine: a load was committed
	input            frame_evt,      // a26_video: valid frame end
	input      [10:0] hx,
	input      [9:0]  vy,
	output reg       ce = 0,
	output reg       due = 0,        // a machine edge is due (whether or not ce lets it through)
	output reg       tick = 0,
	output reg       mreset = 1,
	output reg       clr = 0,        // one clock at hold rising: video buffers empty
	output           running,        // status bit 0
	output reg       aligned = 0     // debug
);
	// ratio counter
	reg [18:0] acc = 0;
	wire [19:0] nxt = acc + INC;
	wire edge_now = nxt >= MOD;
	always @(posedge clk) acc <= edge_now ? nxt - MOD : nxt[18:0];

	localparam S_OFF = 0, S_HRST = 1, S_HELD = 2, S_RRST = 3, S_RUN = 4;
	reg [2:0] st = S_OFF;
	reg [6:0] n = 0;
	reg       hold_q = 0, align_pend = 0, align_hold = 0;
	assign running = st == S_RUN || st == S_RRST;
	wire clocked = st == S_HRST || st == S_RRST || (st == S_RUN && !pause && !freeze && !align_hold);

	always @(posedge clk) begin
		hold_q <= hold; clr <= 0;
		ce <= edge_now && clocked;
		due <= edge_now;
		tick <= ce;
		if (ce && (st == S_HRST || st == S_RRST)) n <= n + 1'd1;
		case (st)
		S_HRST: if (n == RST_EDGES) st <= S_HELD;
		S_RRST: if (n == RST_EDGES) begin st <= S_RUN; mreset <= 0; align_pend <= 1; end
		S_RUN:  begin
			if (frame_evt && align_pend) begin align_hold <= 1; align_pend <= 0; end
			if (align_hold && hx == 0 && vy == ALIGN_LINE) begin align_hold <= 0; aligned <= 1; end
			if (realign) begin align_pend <= 1; align_hold <= 0; aligned <= 0; end
		end
		default: ;
		endcase
		if (hold && !hold_q) begin
			st <= S_HRST; n <= 0; mreset <= 1; clr <= 1; align_pend <= 0; align_hold <= 0; aligned <= 0;
		end else if (!hold && hold_q && (st == S_HELD || st == S_HRST)) begin
			if (can_run) begin st <= S_RRST; n <= 0; end
			else st <= S_HELD;
		end
		if (rst) begin st <= S_OFF; mreset <= 1; ce <= 0; align_pend <= 0; align_hold <= 0; end
	end
endmodule

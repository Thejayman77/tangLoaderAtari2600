// a26_switches with T = 100 clocks standing in for 100 ms (1 clock = 1 ms).
// Each case drives Start/Select and counts the clocks Game Reset / Game
// Select are on, and how many separate presses the game sees.
`timescale 1ns/1ns
module tb;
	reg clk = 0, st = 0, se = 0;
	always #1 clk = ~clk;
	wire gr, gs;
	a26_switches #(.T(23'd100)) dut (.clk(clk), .st(st), .se(se), .game_reset(gr), .game_select(gs));
	integer n_gr, n_gs, e_gr, e_gs, first_gr, errs = 0; time t0; reg gr_q, gs_q;
	always @(posedge clk) begin
		gr_q <= gr; gs_q <= gs;
		if (gr) n_gr = n_gr + 1;
		if (gs) n_gs = n_gs + 1;
		if (gr && !gr_q) begin e_gr = e_gr + 1; if (first_gr < 0) first_gr = ($time - t0) / 2; end
		if (gs && !gs_q) e_gs = e_gs + 1;
	end
	task clr; begin n_gr = 0; n_gs = 0; e_gr = 0; e_gs = 0; first_gr = -1; gr_q = 0; gs_q = 0; t0 = $time; end endtask
	task w(input integer c); repeat (c) @(posedge clk); endtask
	task chk(input [8*40-1:0] name, input integer egr, input integer egs, input integer min_gr, input integer max_gr, input integer min_gs, input integer max_gs);
		begin
			w(400);
			if (e_gr != egr || e_gs != egs || n_gr < min_gr || n_gr > max_gr || n_gs < min_gs || n_gs > max_gs) begin
				errs = errs + 1; $display("FAIL %0s: reset %0d presses %0d clocks, select %0d presses %0d clocks", name, e_gr, n_gr, e_gs, n_gs);
			end else $display("ok   %0s: reset %0d presses %0d clocks (first %0d clocks after the case began), select %0d presses %0d clocks", name, e_gr, n_gr, first_gr, e_gs, n_gs);
			clr;
		end
	endtask
	initial begin
		w(5); clr;
		st = 1; w(50); st = 0;                      chk("Start tap 50 ms", 1, 0, 100, 102, 0, 0);
		st = 1; w(2); st = 0;                       chk("Start tap 2 ms", 1, 0, 100, 102, 0, 0);
		se = 1; w(30); se = 0;                      chk("Select tap 30 ms", 0, 1, 0, 0, 100, 102);
		st = 1; w(800); st = 0;                     chk("Start held 800 ms", 1, 0, 690, 702, 0, 0);
		st = 1; w(40); se = 1; w(1200); st = 0; se = 0; chk("hotkey: Start then Select", 0, 0, 0, 0, 0, 0);
		se = 1; se = 1; st = 1; w(1200); st = 0; se = 0; chk("hotkey: together", 0, 0, 0, 0, 0, 0);
		st = 1; w(20); st = 0; w(20); se = 1; w(20); se = 0; chk("Start tap, Select tap, no overlap", 1, 1, 100, 102, 100, 102);
		st = 1; w(300); se = 1; w(1200); st = 0; se = 0; chk("Start held, then hotkey", 1, 0, 190, 202, 0, 0);
		st = 1; w(20); st = 0; w(110); se = 1; w(20); se = 0; chk("Select tap during Start delivery", 1, 1, 100, 102, 100, 102);
		st = 1; w(20); st = 0; w(110); st = 1; w(20); st = 0; chk("Start double tap", 2, 0, 200, 204, 0, 0);
`ifdef FORCE_FAIL
		errs = errs + 1;
`endif
		if (errs) $fatal(1, "FAIL");
		$display("PASS"); $finish;
	end
endmodule

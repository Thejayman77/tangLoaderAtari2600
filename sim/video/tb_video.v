// a26_video + a26_clock testbench (docs/VIDEO.md acceptance, in simulation).
// A stand-in TIA on the DQCE-gated pixel clock draws frames of chosen lengths;
// the checker reads the scaler's output.
//   TEST=1  262-line frames, content = frame id: after alignment every screen
//           frame shows exactly the next game frame, never two frames mixed;
//           latency endpoint <= 3.2 ms (1502x640, ALIGN_LINE=580).
//   TEST=2  270-line frames: repeats, never a mixed frame, ids never go back.
//   TEST=3  250-line frames: drops, never a mixed frame.
//   TEST=4  a 100-line glitch frame among 262s: never shown.
//   TEST=5  geometry: content = (line + pixel) mod 128, every mode checked
//           pixel by pixel against the expected source pixel, Sharp and
//           Smooth (every sample and both weights).
//   TEST=6  Smooth/Sharp in RGB (through a26_blend), a vertical edge: each
//           pixel against an exact area-weighted mix of the source pixels it
//           covers, and every row of the edge identical.
//   TEST=7  the same with a one-pixel checkerboard (every pixel an edge).
//   TEST=8  save-state previews (docs/STATES.md 12.2), through the shell's
//           register handshake (65,535-clock timeout): acquire with a fresh
//           frame pending and just after the swap point; the picture read
//           back exactly (rows past the count black) while the screen
//           scans out; pictures streamed into P shown only whole, from a
//           frame boundary, never torn; bytes streamed while P is shown
//           dropped; rapid slot changes, Back mid-switch, an upload cut
//           short; release and resume: W and D unchanged in SDRAM, the next
//           frames correct; the session closing and the game resuming at
//           once while P is shown and while switching: the machine held
//           until the release is done, W and D unchanged.
//   TEST=9  early Continue dismissal: centered preview to live Auto video,
//           displayed-pixel continuity, later hysteresis and Std override.
`timescale 1ns/1ps
module tb;
	reg clk = 0; always #8.6806 clk = ~clk;
	reg rst = 1;
	// screen counters
	reg [10:0] hx = 0; reg [9:0] vy = 0;
	always @(posedge clk) begin
		hx <= hx == 1501 ? 11'd0 : hx + 1'd1;
		if (hx == 1501) vy <= vy == 639 ? 10'd0 : vy + 1'd1;
	end
	reg hold = 0; reg [3:0] vid_opt = 0; reg [3:0] vpos = 0;
	reg pause = 0, engaged = 0, resync = 0;
	wire ce, tick, mreset, clr, running, aligned, frame_evt, pv_hold;
	a26_clock clk_u (.clk(clk), .rst(rst), .hold(hold), .can_run(1'b1), .pause(pause), .freeze(pv_hold), .realign(1'b0),
		.frame_evt(frame_evt), .hx(hx), .vy(vy), .ce(ce), .due(), .tick(tick), .mreset(mreset), .clr(clr), .running(running), .aligned(aligned));
	// DQCE: the enable is latched on the falling edge
	reg ce_l = 0; always @(negedge clk) ce_l <= ce;
	wire mclk = clk & ce_l;

	// stand-in TIA
	integer flen = 262;            // lines in the frame being drawn
	integer next_len = 262;
	integer vb_lo = 40, vb_hi = 232;
	reg [8:0] tl = 0; reg [7:0] tc = 0; reg [15:0] fid = 1;
	reg hsyn = 0, vsyn = 0, hbl = 1, vbl = 1; reg [6:0] colu = 0;
	integer content = 0;           // 0: frame id, 1: (line + pixel) mod 128, 2: vertical edge, 3: checkerboard
	localparam [6:0] C_A = 7'h07, C_B = 7'h30;   // the edge's two colours (palette indexes)
	wire [7:0] pxn = tc - 8'd67;
	always @(posedge mclk) begin
		if (mreset) begin tl <= 0; tc <= 0; end
		else begin
			if (tc == 227) begin
				tc <= 0;
				if (tl == flen - 1) begin tl <= 0; fid <= fid + 1'd1; flen = next_len; end
				else tl <= tl + 1'd1;
			end else tc <= tc + 1'd1;
		end
		hsyn <= tc >= 16 && tc < 32;
		vsyn <= (tl == 0 && tc >= 10) || tl == 1 || tl == 2 || (tl == 3 && tc < 10);   // written after WSYNC
		hbl  <= tc < 68;
		vbl  <= tl < vb_lo || tl >= vb_hi;
		colu <= (tc >= 67 && tc < 227 && !(tl < vb_lo || tl >= vb_hi))
		        ? (content == 0 ? (fid % 127) + 1 : content == 1 ? (tl + pxn) % 128
		           : content == 2 ? (pxn < 77 ? C_A : C_B) : ((tl + pxn) & 1) ? C_A : C_B) : 7'd0;
	end

	wire [6:0] pix, pix_b, pix_c, pix_d; wire [1:0] pix_h; wire pix_v, pix_on;
	wire [8:0] flen_d, vb0, vb1, wst; wire [23:0] lat; wire [7:0] drops, reps, early, ovf; wire init;
	wire sclk, cke, cs_n, ras_n, cas_n, we_n; wire [10:0] a; wire [1:0] ba; wire [3:0] dqm; wire [31:0] dq;
	reg creq = 0, cwe = 0; reg [15:0] caddr = 0; reg [7:0] cwd = 0; wire cack; wire [7:0] crd;
	reg st_wr = 0; reg [23:0] st_addr = 0; reg [7:0] st_data = 0;
	a26_video dut (.clk(clk), .rst(rst), .clr(clr), .resync(resync),
		.pv_engaged(engaged), .creg_req(creq), .creg_we(cwe), .creg_addr(caddr), .creg_wdata(cwd), .pv_ack(cack), .pv_rd(crd), .pv_hold(pv_hold),
		.st_wr(st_wr), .st_addr(st_addr), .st_data(st_data), .tick(tick), .hsyn(hsyn), .vsyn(vsyn), .hbl(hbl), .vbl(vbl), .colu(colu),
		.vpos(vpos), .frame_evt(frame_evt), .hx(hx), .vy(vy), .vid_opt(vid_opt), .pix(pix), .pix_b(pix_b), .pix_c(pix_c), .pix_d(pix_d), .pix_h(pix_h), .pix_v(pix_v), .pix_on(pix_on),
		.dbg_flen(flen_d), .dbg_vb0(vb0), .dbg_vb1(vb1), .dbg_wstart(wst), .dbg_lat(lat),
		.dbg_drops(drops), .dbg_repeats(reps), .dbg_early(early), .dbg_ovf(ovf), .dbg_init(init),
		.sdram_clk(sclk), .sdram_cke(cke), .sdram_cs_n(cs_n), .sdram_ras_n(ras_n), .sdram_cas_n(cas_n), .sdram_we_n(we_n),
		.sdram_addr(a), .sdram_ba(ba), .sdram_dqm(dqm), .sdram_dq(dq));
	wire [23:0] rgb; wire rgb_on;
	a26_blend #(.PALETTE("../../src/a26_palette.hex")) blend (.clk(clk), .a(pix), .b(pix_b), .c(pix_c), .d(pix_d),
		.h(pix_h), .v(pix_v), .on(pix_on), .rgb(rgb), .rgb_on(rgb_on));
	reg [23:0] tpal [0:127]; initial $readmemh("../../src/a26_palette.hex", tpal);
	sdram_model mem (.clk(sclk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .a(a), .ba(ba), .dqm(dqm), .dq(dq));

	// checker: screen coordinates of the pixel coming out now (PIPE = 4)
	reg [10:0] hx_d [0:6]; reg [9:0] vy_d [0:6];
	integer k;
	always @(posedge clk) begin
		hx_d[0] <= hx; vy_d[0] <= vy;
		for (k = 1; k < 7; k = k + 1) begin hx_d[k] <= hx_d[k-1]; vy_d[k] <= vy_d[k-1]; end
	end
	wire [10:0] ox = hx_d[3]; wire [9:0] oy = vy_d[3];
	wire [10:0] qx = hx_d[6]; wire [9:0] qy = vy_d[6];   // a26_blend's output, 3 clocks later
	integer errs = 0, sframes = 0, last_id = -1, cur_id, mixed = 0, nreps = 0, ndrops = 0, glitch_shown = 0;
	integer x0, pw, y0, ph, srow, scol, exp_v, line_v, exp_w, exp_v2, fr, nblends = 0;
	function integer src(input integer r, input integer c);   // the source pixel as shown
		integer lv;
		begin
			lv = r + wst;
			src = (lv < 40 || lv >= 232 || r >= 240 || c >= 160) ? 0 :
			      content == 1 ? (lv + c) % 128 : content == 2 ? (c < 77 ? C_A : C_B) : ((lv + c) & 1) ? C_A : C_B;
			if (vid_opt[3] && (r < 8 || r >= 232 || c < 8 || c >= 152)) src = 0;
		end
	endfunction
	integer glitch_id = -1, judged = 0;
	reg judge8 = 0;
	always @(posedge clk) if (oy == 0 && ox == 0) begin
		// a screen frame finished (its picture lines were 0..599): judge it
		if (cur_id >= 0 && (`TEST < 5 || (`TEST == 8 && judge8))) begin
			if (last_id >= 0) begin
				if (cur_id < last_id) begin $display("frame id went back %0d -> %0d", last_id, cur_id); errs = errs + 1; end
				if (cur_id == last_id) nreps = nreps + 1;
				if (cur_id > last_id + 1) ndrops = ndrops + cur_id - last_id - 1;
			end
			if (glitch_id >= 0 && cur_id == (glitch_id % 127) + 1) glitch_shown = glitch_shown + 1;
			last_id = cur_id; judged = judged + 1;
		end
		cur_id = -1; sframes = sframes + 1;
	end
	always @(posedge clk) if (pix_on && pix != 0 && (`TEST < 5 || (`TEST == 8 && judge8))) begin
		if (cur_id < 0) cur_id = pix;
		else if (pix != cur_id) begin
			if (mixed < 5) $display("mixed frame at screen frame %0d (%0d,%0d): %0d and %0d", sframes, ox, oy, cur_id, pix);
			mixed = mixed + 1;
		end
	end
	// geometry check (TEST 5)
	reg chk = 0;
	always @(posedge clk) if (`TEST == 5 && chk) begin
		x0 = vid_opt[2] ? 0 : vid_opt[0] ? 112 : 192; pw = vid_opt[2] ? 1024 : vid_opt[0] ? 800 : 640;
		y0 = (vid_opt[2] | vid_opt[0]) ? 0 : 60;      ph = (vid_opt[2] | vid_opt[0]) ? 600 : 480;
		if (ox >= x0 && ox < x0 + pw && oy >= y0 && oy < y0 + ph) begin
			srow = (oy - y0) * 240 / ph; scol = (ox - x0) * 160 / pw;
			exp_v = src(srow, scol);
			// Smooth: the middle line of five mixes the next row half and half;
			// in Stretch a pixel ending past its column mixes in the next column
			fr = ((ox - x0) * 5) % 32;
			exp_v2 = !vid_opt[1] && ph == 600 && (oy - y0) % 5 == 2;
			exp_w = !vid_opt[1] && pw == 1024 && fr >= 28 ? (fr == 28 ? 1 : fr == 31 ? 3 : 2) : 0;
			if (exp_w || exp_v2) nblends = nblends + 1;
			if (!pix_on || pix != exp_v || pix_h != exp_w || pix_v != exp_v2 || (exp_w && pix_b != src(srow, scol + 1))
			    || (exp_v2 && pix_c != src(srow + 1, scol)) || (exp_w && exp_v2 && pix_d != src(srow + 1, scol + 1))) begin
				if (errs < 8) $display("geometry opt %b (%0d,%0d) row %0d col %0d: got %0d/%0d/%0d/%0d h%0d v%0d want %0d/%0d/%0d/%0d h%0d v%0d",
					vid_opt, ox, oy, srow, scol, pix, pix_b, pix_c, pix_d, pix_h, pix_v,
					exp_v, src(srow, scol + 1), src(srow + 1, scol), src(srow + 1, scol + 1), exp_w, exp_v2);
				errs = errs + 1;
			end
		end else if (pix_on) begin
			if (errs < 8) $display("pixel outside the picture at (%0d,%0d)", ox, oy); errs = errs + 1;
		end
	end

	// RGB check (TESTS 6, 7): the exact area-weighted mix of the source pixels
	// a screen pixel covers. Smooth's weights are quarters (the true shares in
	// Stretch are fifths), so Smooth Stretch is allowed 0.1 of full scale;
	// Fill and Sharp must match to rounding.
	reg [23:0] edge_ref [0:1023]; reg edge_have = 0;
	integer ch, cc, rr, tol, worst = 0, nchecked = 0, edge_bad = 0;
	real xa, xb, ya, yb, wx, wy, acc [0:2];
	always @(posedge clk) if ((`TEST == 6 || `TEST == 7) && chk) begin
		x0 = vid_opt[2] ? 0 : vid_opt[0] ? 112 : 192; pw = vid_opt[2] ? 1024 : vid_opt[0] ? 800 : 640;
		y0 = (vid_opt[2] | vid_opt[0]) ? 0 : 60;      ph = (vid_opt[2] | vid_opt[0]) ? 600 : 480;
		if (qx >= x0 && qx < x0 + pw && qy >= y0 && qy < y0 + ph) begin
			if (vid_opt[1]) begin   // Sharp: the nearest pixel
				exp_v = src((qy - y0) * 240 / ph, (qx - x0) * 160 / pw);
				for (ch = 0; ch < 3; ch = ch + 1) acc[ch] = tpal[exp_v][8 * ch +: 8];
				tol = 0;
			end else begin
				xa = (qx - x0) * 160.0 / pw; xb = (qx - x0 + 1) * 160.0 / pw;
				ya = (qy - y0) * 240.0 / ph; yb = (qy - y0 + 1) * 240.0 / ph;
				for (ch = 0; ch < 3; ch = ch + 1) acc[ch] = 0;
				for (rr = $rtoi(ya); rr < yb; rr = rr + 1)
					for (cc = $rtoi(xa); cc < xb; cc = cc + 1) begin
						wx = ((cc + 1 < xb ? cc + 1 : xb) - (cc > xa ? cc : xa)) / (xb - xa);
						wy = ((rr + 1 < yb ? rr + 1 : yb) - (rr > ya ? rr : ya)) / (yb - ya);
						for (ch = 0; ch < 3; ch = ch + 1) acc[ch] = acc[ch] + wx * wy * tpal[src(rr, cc)][8 * ch +: 8];
					end
				tol = pw == 1024 ? 26 : 1;
			end
			for (ch = 0; ch < 3; ch = ch + 1) begin
				k = rgb[8 * ch +: 8] - $rtoi(acc[ch] + 0.5); if (k < 0) k = -k;
				if (k > worst && !vid_opt[1]) worst = k;
				if (k > tol) begin
					if (errs < 8) $display("rgb opt %b (%0d,%0d) channel %0d: got %0d want %0d", vid_opt, qx, qy, ch, rgb[8 * ch +: 8], $rtoi(acc[ch] + 0.5));
					errs = errs + 1;
				end
			end
			nchecked = nchecked + 1;
			// the edge (TEST 6): every row well inside the picture equals row 300's pixel
			if (`TEST == 6 && (qy - y0) * 240 / ph >= 30 && (qy - y0) * 240 / ph < 200) begin
				if (qy - y0 == ph / 2) begin edge_ref[qx] = rgb; if (qx == x0 + pw - 1) edge_have = 1; end
				else if (edge_have && rgb != edge_ref[qx]) begin
					if (edge_bad < 4) $display("edge opt %b: row %0d differs at x %0d: %h, row %0d had %h", vid_opt, qy, qx, rgb, y0 + ph / 2, edge_ref[qx]);
					edge_bad = edge_bad + 1; errs = errs + 1;
				end
			end
		end else if (rgb_on) begin
			if (errs < 8) $display("rgb outside the picture at (%0d,%0d)", qx, qy); errs = errs + 1;
		end
	end

	// ---------------------------------------------------------------- TEST 8
	// what a screen frame may show: D (the frame id did, or black), picture A
	// or B (pattern, black past its rows); a frame must match one allowed
	// fully (Sharp 640 x 480: row (y-60)/2, column (x-192)/4)
	integer did = 0, rowsA = 200, rowsB = 120, allow = 1, torn = 0, n_ok_d = 0, n_ok_a = 0, n_ok_b = 0;
	reg okd = 1, oka = 1, okb = 1;
	function integer pat(input integer which, input integer r, input integer c);
		pat = which == 3 ? ((r >= 24 && r < 216) ? 7 : 0) : which == 1 ? (r >= rowsA ? 0 : (r * 3 + c) % 128) : (r >= rowsB ? 0 : (r + c * 5 + 17) % 128);
	endfunction
	integer prw, pcl, bx, by, bv;
	always @(posedge clk) if (`TEST == 8 && pix_on) begin
		prw = (oy - 60) / 2; pcl = (ox - 192) / 4;
		if (!(pix == 0 || pix == did)) begin if (okd) begin bx = ox; by = oy; bv = pix; end okd = 0; end
		if (pix != pat(1, prw, pcl)) oka = 0;
		if (pix != pat(2, prw, pcl)) okb = 0;
	end
	reg mon8 = 0;                                 // judging from the first acquire on
	always @(posedge clk) if (`TEST == 8 && oy == 0 && ox == 0 && !mon8) begin okd = 1; oka = 1; okb = 1; end
	always @(posedge clk) if (`TEST == 8 && oy == 0 && ox == 0 && mon8) begin
		if (okd) n_ok_d = n_ok_d + 1; if (oka) n_ok_a = n_ok_a + 1; if (okb) n_ok_b = n_ok_b + 1;
		if (!((allow[0] && okd) || (allow[1] && oka) || (allow[2] && okb))) begin
			if (torn < 5) $display("screen frame %0d matches nothing allowed (allow %b: D %0d A %0d B %0d; first non-D pixel (%0d,%0d) = %0d, D id %0d)", sframes, allow[2:0], okd, oka, okb, bx, by, bv, did);
			torn = torn + 1;
		end
		okd = 1; oka = 1; okb = 1;
	end
	// the shell's handshake: one access, a one-clock request, at most 65,535
	// clocks for the answer
	integer maxwait = 0;
	task creg(input w, input [15:0] ad, input [7:0] wd, output [7:0] rd);
		integer n;
		begin
			@(posedge clk); caddr <= ad; cwe <= w; cwd <= wd; creq <= 1; @(posedge clk); creq <= 0; n = 0;
			while (!cack) begin
				@(posedge clk); n = n + 1;
				if (n >= 65535) begin $display("register %h: no answer within the shell's timeout", ad); errs = errs + 1; disable creg; end
			end
			rd = crd; if (n > maxwait) maxwait = n;
		end
	endtask
	reg [7:0] tmp;
	task wr(input [15:0] ad, input [7:0] v); creg(1, ad, v, tmp); endtask
	task rdv(input [15:0] ad, output [7:0] v); creg(0, ad, 8'd0, v); endtask
	// poll 0xD13 until (status & mask) == want, at most two screen frames
	task waitst(input [7:0] mask, input [7:0] want, input [8*24-1:0] what);
		integer t;
		begin
			t = 0; rdv(16'h0D13, tmp);
			while ((tmp & mask) != want) begin
				repeat (200) @(posedge clk); t = t + 200; rdv(16'h0D13, tmp);
				if (t > 2 * 1502 * 640) begin $display("status %b: %0s did not happen within two frames", tmp, what); errs = errs + 1; disable waitst; end
			end
		end
	endtask
	task stream(input integer which, input integer rows, input integer upto);
		integer o;
		begin
			for (o = 0; o < rows * 160 && o < upto; o = o + 1) begin
				@(posedge clk); st_wr <= 1; st_addr <= 24'h500000 + o; st_data <= pat(which, o / 160, o % 160);
				@(posedge clk); st_wr <= 0; repeat (2) @(posedge clk);
			end
		end
	endtask
	// SDRAM snapshot of a buffer (the model's array: rows 0-255, {row, bank, col})
	reg [31:0] snapW [0:9599], snapD [0:9599];
	function [17:0] mi(input [1:0] b, input integer r, input integer w);   // model index of buffer b, row r, word w
		mi = {b, r[7:0], w[7:0]};
	endfunction
	integer r8, w8, diffs;
	task snap(input [1:0] bw_, input [1:0] bd_);
		for (r8 = 0; r8 < 240; r8 = r8 + 1) for (w8 = 0; w8 < 40; w8 = w8 + 1) begin
			snapW[r8 * 40 + w8] = mem.mem[mi(bw_, r8, w8)]; snapD[r8 * 40 + w8] = mem.mem[mi(bd_, r8, w8)];
		end
	endtask
	task same(input [1:0] bw_, input [1:0] bd_, input [8*16-1:0] what);
		begin
			diffs = 0;
			for (r8 = 0; r8 < 240; r8 = r8 + 1) for (w8 = 0; w8 < 40; w8 = w8 + 1)
				if (snapW[r8 * 40 + w8] !== mem.mem[mi(bw_, r8, w8)] || snapD[r8 * 40 + w8] !== mem.mem[mi(bd_, r8, w8)]) diffs = diffs + 1;
			if (diffs) begin $display("%0s: W or D changed in SDRAM (%0d words)", what, diffs); errs = errs + 1; end
		end
	endtask
	// read the whole picture through the registers, check it against SDRAM
	integer pr, pc, rows_d, bad_rd;
	reg [7:0] v8; reg [31:0] wd32;
	task readpic(input [1:0] bd_);
		begin
			rdv(16'h0D14, v8); rows_d = v8; bad_rd = 0;
			for (pr = 0; pr < 240; pr = pr + 1) for (pc = 0; pc < 160; pc = pc + 1) begin
				rdv(16'h4000 + pr * 160 + pc, v8);
				wd32 = mem.mem[mi(bd_, pr, pc / 4)];
				if (v8 !== (pr >= rows_d ? 8'd0 : {1'b0, wd32[8 * (pc % 4) +: 7]})) begin
					if (bad_rd < 4) $display("picture (%0d,%0d): read %h, SDRAM %h (rows %0d)", pr, pc, v8, wd32, rows_d);
					bad_rd = bad_rd + 1;
				end
				if (pr < rows_d && v8 != 0 && v8 != did) begin
					if (bad_rd < 4) $display("picture (%0d,%0d): %0d, not the frame's id %0d: two frames mixed", pr, pc, v8, did);
					bad_rd = bad_rd + 1;
				end
			end
			if (bad_rd) errs = errs + 1;
			$display("  picture read: %0d rows, %0d bad, longest answer %0d clocks", rows_d, bad_rd, maxwait);
		end
	endtask
	// the session closes and the game resumes at once (no release command):
	// the machine must not clock until the release is done, and W and D are
	// as at the acquire
	integer t_tl, t_tc, held;
	task close_now(input [1:0] sw_, input [1:0] sd_, input [8*24-1:0] how);
		begin
			t_tl = tl; t_tc = tc; held = 0;
			engaged <= 0; pause <= 0;
			@(posedge clk);
			while (pv_hold) begin
				@(posedge clk); held = held + 1;
				if (tl != t_tl || tc != t_tc) begin $display("%0s: the machine ran before the release", how); errs = errs + 1; disable close_now; end
			end
			same(sw_, sd_, how);
			$display("  %0s: machine held %0d clocks until released", how, held);
		end
	endtask
	// P in SDRAM against a picture
	integer pm;
	task checkp(input integer which, input integer rows);
		begin
			pm = 0;
			for (r8 = 0; r8 < rows; r8 = r8 + 1) for (w8 = 0; w8 < 160; w8 = w8 + 1) begin
				wd32 = mem.mem[mi(dut.pp, r8, w8 / 4)];
				if (wd32[8 * (w8 % 4) +: 7] != pat(which, r8, w8)) begin
					if (pm < 3) $display("  P (%0d,%0d): %h, picture %0d wants %h", r8, w8, wd32[8 * (w8 % 4) +: 7], which, pat(which, r8, w8));
					pm = pm + 1;
				end
			end
			rdv(16'h0D13, tmp);
			$display("  P holds picture %0d: %0d pixels differ, status %b", which, pm, tmp);
			if (pm) errs = errs + 1;
		end
	endtask
	task acquire(input [8*24-1:0] how);
		reg [1:0] b_w, b_d;
		begin
			engaged <= 1;
			wr(16'h0D12, 8'd1);
			waitst(8'h03, 8'h02, "acquire");
			b_w = dut.pw_go ? 0 : dut.bw; b_d = dut.pd;
			did = mem.mem[mi(b_d, 100, 10)] & 8'h7F;   // row 100 is inside the game's picture
			$display("  acquired (%0s): D = buffer %0d (id %0d, %0d rows), W = %0d, P = %0d", how, b_d, did, dut.drows, dut.bw, dut.pp);
			frames(1); @(posedge clk); mon8 = 1;     // judge whole screen frames from the next one
		end
	endtask

	// n screen frame boundaries; returns 8 clocks after the last one, once the
	// judges (on the output, PIPE clocks behind hx/vy) have seen it
	task frames(input integer n); repeat (n) begin @(posedge clk); while (!(hx == 0 && vy == 0)) @(posedge clk); repeat (8) @(posedge clk); end endtask
	reg check_center = 0;
	integer center_frames = 0, center_bad = 0;
	always @(posedge clk) if (`TEST == 9 && check_center && pix_on && ox == 400) begin
		// Sharp 640x480: centered 192-line span is rows 24..215.
		if ((pix != 0) != (oy >= 108 && oy < 492)) begin
			if (center_bad < 3) $display("centering mismatch at output y=%0d, pixel=%0d", oy, pix);
			center_bad = center_bad + 1;
		end
	end
	always @(posedge clk) if (`TEST == 9 && check_center && ox == 0 && oy == 0) center_frames = center_frames + 1;
	integer start_reps, start_drops, i;
	initial begin
		for (i = 0; i < (1<<18); i = i + 1) mem.mem[i] = 32'h5A5A5A5A;   // garbage: must never be shown
		repeat (10) @(posedge clk); rst <= 0;
		wait (init);
		hold <= 1; repeat (2000) @(posedge clk); hold <= 0;
		if (`TEST == 2) next_len = 270;
		if (`TEST == 3) next_len = 250;
		if (`TEST == 5) content = 1;
		if (`TEST == 6) content = 2;
		if (`TEST == 7) content = 3;
		if (`TEST == 9) begin vb_lo = 44; vb_hi = 236; vid_opt = 4'b0010; end
		wait (aligned);
		frames(3);
		$display("aligned; wstart %0d flen %0d lat %0d clocks (%0.3f ms)", wst, flen_d, lat, lat / 57600.0);
		start_reps = nreps; start_drops = ndrops;
		case (`TEST)
		9: begin
			// Pause before the old startup filter finishes (observed on hardware).
			frames(20); wait (tl == 122); pause <= 1; repeat (50) @(posedge clk);
			acquire("initial Auto position");
			wr(16'h0D16, 240); stream(3, 240, 38400);
			wr(16'h0D12, 3); waitst(8'h04, 8'h04, "centered saved preview");
			frames(2); check_center = 1; frames(3);
			wr(16'h0D12, 0); waitst(8'hFF, 0, "dismiss preview");
			engaged <= 0; pause <= 0; frames(40); check_center = 0;
			if (center_bad || center_frames < 40) begin
				$display("preview dismissal: %0d wrong pixels in %0d checked frames", center_bad, center_frames); errs = errs + 1;
			end
			$display("preview dismissal: %0d centered frames, %0d wrong pixels", center_frames, center_bad);
			// Later short-lived span changes must not use the fast startup path.
			wait (tl == 5); vb_lo = 46; vb_hi = 238; frames(2);
			if (wst != 20) begin $display("short span change moved Auto"); errs = errs + 1; end
			wait (tl == 5); vb_lo = 44; vb_hi = 236; frames(4);
			if (wst != 20) begin $display("transient span persisted"); errs = errs + 1; end
			wait (tl == 5); vb_lo = 46; vb_hi = 238; frames(20);
			if (wst != 20) begin $display("later centering moved before stability filter"); errs = errs + 1; end
			frames(15);
			if (wst != 22) begin $display("later stable span did not center: %0d", wst); errs = errs + 1; end
			vpos = 1; frames(2);
			if (wst != 16) begin $display("Std changed"); errs = errs + 1; end
			vpos = 0; frames(2);
			if (wst != 22) begin $display("Auto restore wrong"); errs = errs + 1; end

		end
		1: begin
			frames(12);
			if (nreps != start_reps || ndrops != start_drops) begin $display("repeats %0d drops %0d after alignment", nreps - start_reps, ndrops - start_drops); errs = errs + 1; end
			if (lat > 184320 || lat == 0) begin $display("latency %0d clocks over 3.2 ms", lat); errs = errs + 1; end
		end
		2: begin frames(40); if (nreps - start_reps < 1) begin $display("270 lines: no repeat in 40 frames"); errs = errs + 1; end end
		3: begin frames(40); if (ndrops - start_drops < 1) begin $display("250 lines: no drop in 40 frames"); errs = errs + 1; end end
		4: begin
			frames(2); @(posedge mclk); wait (tl == 5); next_len = 100; glitch_id = fid + 1;
			wait (fid == glitch_id); next_len = 262; frames(6);
			if (glitch_shown) begin $display("glitch frame shown"); errs = errs + 1; end
		end
		5: begin
			// Sharp: 640x480, fill, stretch, hide overscan, all; Smooth: 640x480, fill, stretch, all
			for (i = 0; i < 9; i = i + 1) begin
				chk = 0;
				vid_opt = i == 0 ? 4'b0010 : i == 1 ? 4'b0011 : i == 2 ? 4'b0110 : i == 3 ? 4'b1010 : i == 4 ? 4'b1111 :
				          i == 5 ? 4'b0000 : i == 6 ? 4'b0001 : i == 7 ? 4'b0100 : 4'b1101;
				frames(1); chk = 1; frames(2);
				$display("  opt %b checked, blended pixels so far %0d, errors %0d", vid_opt, nblends, errs);
			end
			if (nblends == 0) begin $display("Smooth never blended"); errs = errs + 1; end
			if (errs == 0) $display("geometry: Sharp and Smooth, every mode, all match");
		end
		8: begin : t8
			reg [1:0] sw_, sd_;
			vid_opt = 4'b0010;                        // Sharp 640 x 480
			// 1: pause right after a frame ended (published, fresh: waiting
			// for the swap), acquire at once
			@(posedge mclk); wait (tl == 1); pause <= 1; frames(0);
			repeat (50) @(posedge clk);
			if (!dut.fresh && !dut.pub_req) $display("  (note: no frame pending at pause)");
			allow = 1; acquire("fresh frame pending");
			sw_ = dut.bw; sd_ = dut.pd; snap(sw_, sd_);
			readpic(sd_);
			frames(1);
			// 2: picture A into P, shown only whole, from a boundary
			wr(16'h0D16, rowsA); stream(1, rowsA, 99999); repeat (100) @(posedge clk); checkp(1, rowsA);
			allow = 3; wr(16'h0D12, 8'd3); waitst(8'h04, 8'h04, "show A");
			frames(1); allow = 2; frames(2);
			if (n_ok_a < 2) begin $display("picture A never shown whole"); errs = errs + 1; end
			// bytes while A is shown: dropped, screen unchanged
			stream(2, 1, 64); rdv(16'h0D13, tmp);
			if (!tmp[5]) begin $display("stream bytes while P shown were not refused"); errs = errs + 1; end
			frames(2);
			// 3: rapid change to B: back to D, bytes before writable dropped,
			// then B, shown whole
			allow = 3; wr(16'h0D12, 8'd2); stream(2, 1, 32); rdv(16'h0D13, tmp);
			if (!tmp[5] && !tmp[4]) begin $display("bytes before P was writable were not refused"); errs = errs + 1; end
			waitst(8'h10, 8'h10, "P writable");
			frames(1); allow = 1; frames(1);
			wr(16'h0D16, rowsB); stream(2, rowsB, 99999);
			allow = 5; wr(16'h0D12, 8'd3); waitst(8'h04, 8'h04, "show B");
			frames(2);
			if (n_ok_b < 1) begin $display("picture B never shown whole"); errs = errs + 1; end
			// 4: Back in the middle of switching to A, upload cut short
			allow = 5; wr(16'h0D12, 8'd2); waitst(8'h10, 8'h10, "P writable");
			frames(1); allow = 1; wr(16'h0D16, rowsA); stream(1, rowsA, 3000);   // cut short
			wr(16'h0D12, 8'd0); waitst(8'hFF, 8'h00, "release");
			frames(2);
			same(sw_, sd_, "after release");
			// 5: resume: frames go on, nothing mixed
			mon8 = 0; engaged <= 0; pause <= 0; frames(2); judge8 = 1; mixed = 0; frames(8);
			if (mixed) begin $display("mixed frames after resume"); errs = errs + 1; end
			judge8 = 0;
			// 6: acquire again, requested just after the swap point
			wait (tl == 120); pause <= 1; wait (hx == 2 && vy == 600); allow = 1; acquire("just after the swap point");
			sw_ = dut.bw; sd_ = dut.pd; snap(sw_, sd_);
			wr(16'h0D16, rowsB); stream(2, rowsB, 99999); allow = 5; wr(16'h0D12, 8'd3);
			wr(16'h0D12, 8'd0);                        // release while switching
			waitst(8'hFF, 8'h00, "release while switching"); allow = 1; frames(2);
			same(sw_, sd_, "after release 2");
			mon8 = 0; engaged <= 0; pause <= 0; frames(2); judge8 = 1; mixed = 0; frames(6);
			if (mixed) begin $display("mixed frames after the second resume"); errs = errs + 1; end
			judge8 = 0;
			// 7: session closed and game resumed at once while P is shown
			wait (tl == 150); pause <= 1; frames(0); repeat (50) @(posedge clk); allow = 1; acquire("for close while shown");
			sw_ = dut.bw; sd_ = dut.pd; snap(sw_, sd_);
			wr(16'h0D16, rowsA); stream(1, rowsA, 99999); allow = 3; wr(16'h0D12, 8'd3); waitst(8'h04, 8'h04, "show A");
			frames(1); allow = 3;
			mon8 = 0; close_now(sw_, sd_, "closed while P shown");
			allow = 1; frames(2); judge8 = 1; mixed = 0; frames(4);
			if (mixed) begin $display("mixed frames after closing while shown"); errs = errs + 1; end
			judge8 = 0;
			// 8: the same while switching to P
			wait (tl == 60); pause <= 1; frames(0); repeat (50) @(posedge clk); allow = 1; acquire("for close while switching");
			sw_ = dut.bw; sd_ = dut.pd; snap(sw_, sd_);
			wr(16'h0D16, rowsB); stream(2, rowsB, 99999); allow = 5; wr(16'h0D12, 8'd3);
			mon8 = 0; close_now(sw_, sd_, "closed while switching");
			allow = 1; frames(2); judge8 = 1; mixed = 0; frames(4);
			if (mixed) begin $display("mixed frames after closing while switching"); errs = errs + 1; end
			judge8 = 0;
			if (torn) begin $display("%0d screen frames torn or wrong", torn); errs = errs + 1; end
			$display("  screen frames whole: D %0d, A %0d, B %0d; longest register answer %0d clocks", n_ok_d, n_ok_a, n_ok_b, maxwait);
		end
		6, 7: begin
			// Smooth Stretch, Smooth Fill, Sharp Stretch, Smooth Stretch + hide overscan
			for (i = 0; i < 4; i = i + 1) begin
				chk = 0; edge_have = 0;
				vid_opt = i == 0 ? 4'b0100 : i == 1 ? 4'b0001 : i == 2 ? 4'b0110 : 4'b1100;
				frames(1); chk = 1; frames(2);
				$display("  opt %b: %0d pixels checked, worst Smooth difference %0d of 255, errors %0d", vid_opt, nchecked, worst, errs);
			end
		end
		endcase
		$display("TEST %0d: judged %0d screen frames %0d repeats %0d drops %0d mixed %0d errors %0d | dut repeats %0d drops %0d early %0d ovf %0d | model errors %0d",
			`TEST, judged, sframes, nreps, ndrops, mixed, errs, reps, drops, early, ovf, mem.errors);
		if (`TEST < 5 && judged < 8) begin $display("only %0d frames judged", judged); errs = errs + 1; end
`ifdef FORCE_FAIL
		errs = errs + 1;   // checks the runner reports a failure
`endif
		if (errs || mixed || early || ovf || mem.errors) $fatal(1, "FAIL");
		$display("PASS");
		$finish;
	end
endmodule

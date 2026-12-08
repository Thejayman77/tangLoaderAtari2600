// a26_video: the Atari core's picture path (docs/VIDEO.md), all on the
// 57.6 MHz pixel clock:
//
//   TIA outputs -> frame writer (capture window, VBLANK span, end of frame)
//               -> write FIFO -> tl_sdram -> three frame buffers in SDRAM
//   buffer roles W / R / D with per-buffer row counts, publish only once
//   the frame's writes have landed, screen swap at line 600
//   -> line reader (two-row line buffer, read requests tagged with D)
//   -> scaler (640 x 480, Fill 800 x 600 or Stretch 1024 x 600)
//   -> four colour indexes and two weights out, PIPE clocks after hx/vy
//      (a26_blend mixes them in RGB): pix = (row, col), pix_b = (row, col+1),
//      pix_c = (row+1, col), pix_d = (row+1, col+1); pix_h is the next
//      column's share in quarters, pix_v halves the next row in.
//
// Smooth (vid_opt[1] = 0) blends where a screen pixel falls between two
// source pixels: in Fill and Stretch (2.5 lines per row) the middle line of
// each five is half one row, half the next (2 / 1 / 2); in Stretch (6.4
// pixels per column) a pixel that straddles two columns mixes them by area,
// in quarters; where both happen the four samples mix bilinearly. Sharp,
// and the 4 x 2 default, are nearest.
//
// Save-state previews (docs/STATES.md section 12): while a state session is
// engaged, the S3 acquires the picture on screen (the buffer roles pinned),
// reads it through core registers 0x4000-0xD5FF, and can show another
// picture streamed into the spare buffer P (stream 0x500000 + offset),
// switching at screen frame boundaries; release puts everything back.
//
// The machine runs on the DQCE-gated pixel clock. `tick` is high on the
// pixel clock after a machine edge, when the machine's outputs have settled;
// the writer samples them only then.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a26_video #(
	// SDRAM read capture (tl_sdram): 1 = on the falling edge at the SDRAM's
	// CL edge (measured on the board 2026-11-27)
	parameter integer RD_NEG = 1
) (
	input             clk,
	input             rst,
	input             clr,              // hold: every buffer empty (black), auto window back to Std
	input             resync,           // a save state was loaded: drop the frame being captured
	// save-state previews (core registers 0xD12-0xD16, 0x4000-0xD5FF; stream 0x500000)
	input             pv_engaged,       // a state session is engaged (a26_machine)
	input             creg_req, creg_we,
	input      [15:0] creg_addr,
	input      [7:0]  creg_wdata,
	output reg        pv_ack = 0,
	output reg [7:0]  pv_rd = 0,
	output            pv_hold,          // to a26_clock: no machine clock until the previews are released
	input             st_wr,
	input      [23:0] st_addr,
	input      [7:0]  st_data,
	// machine (sampled on tick)
	input             tick,
	input             hsyn, vsyn, hbl, vbl,
	input      [6:0]  colu,
	input      [3:0]  vpos,             // Vertical pos option: Auto, Std, -8, -4, +4, +8
	output reg        frame_evt = 0,    // a frame of a valid length ended (alignment)
	// screen
	input      [10:0] hx,               // 0..1501
	input      [9:0]  vy,               // 0..639
	input      [3:0]  vid_opt,          // 0xB00: [0] fill, [1] sharp, [2] stretch, [3] hide overscan
	output reg [6:0]  pix = 0,          // colour index, PIPE clocks after hx/vy
	output reg [6:0]  pix_b = 0, pix_c = 0, pix_d = 0,   // the neighbours (Smooth)
	output reg [1:0]  pix_h = 0,        // the next column's share in quarters
	output reg        pix_v = 0,        // half the next row
	output reg        pix_on = 0,       // inside the picture area (else black)
	// debug (docs/VIDEO.md acceptance)
	output reg [8:0]  dbg_flen = 0,     // last ended frame's length in lines
	output reg [8:0]  dbg_vb0 = 0, dbg_vb1 = 0,   // last frame's VBLANK-off span
	output reg [8:0]  dbg_wstart = 16,
	output reg [23:0] dbg_lat = 0,      // publish -> first pixel of row 0, pixel clocks
	output reg [7:0]  dbg_drops = 0, dbg_repeats = 0, dbg_early = 0, dbg_ovf = 0,
	output            dbg_init,
	// SDRAM
	output            sdram_clk, sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n,
	output     [10:0] sdram_addr,
	output     [1:0]  sdram_ba,
	output     [3:0]  sdram_dqm,
	inout      [31:0] sdram_dq
);
	localparam integer PIPE = 4;
	localparam [10:0]  H_LAST = 11'd1501;          // last pixel clock of a screen line

	// ------------------------------------------------------------------
	// buffer roles
	reg [1:0] bw = 0, br = 1, bd = 2;
	reg       fresh = 0;
	reg [7:0] cnt0 = 0, cnt1 = 0, cnt2 = 0;      // rows written, per buffer
	reg [1:0] d_lat = 2;                          // D as the reader uses it this screen frame
	reg [7:0] dcnt = 0;
	wire      publish;                            // from the writer, frame landed
	reg [7:0] rows_end = 0;                       // rows the ended frame wrote
	wire      swap_pt = hx == 0 && vy == 600;
	reg       lat_on = 0, lat_shown = 0; reg [23:0] lat_c = 0;

	// previews (the logic at the end)
	reg        pinned = 0;                        // roles held
	reg  [1:0] pd = 0, pp = 0;                    // the pinned D and the preview buffer P
	reg  [7:0] drows = 0, prows = 0;              // their row counts
	wire       show_p_next;                       // P from the next screen frame boundary
	reg        pw_go = 0;                         // a preview write owns the write port
	// gathered words wait in a 4-entry queue for the write port (a line
	// reader burst and a refresh can hold the port for several words' time)
	(* syn_ramstyle = "distributed_ram" *) reg [52:0] pq [0:3]; reg [1:0] pq_wp = 0, pq_rp = 0; reg [2:0] pq_n = 0;
	wire       pw_due = pq_n != 0;
	reg [20:0] pw_addr = 0; reg [31:0] pw_word = 0;
	reg        pr_go = 0, pr_own = 0;             // a preview row fetch owns the read port / its burst
	reg [12:0] pr_row = 0;

	function [7:0] cnt_of(input [1:0] b, input [7:0] c0, c1, c2);
		cnt_of = b == 0 ? c0 : b == 1 ? c1 : c2;
	endfunction

	always @(posedge clk) begin : roles
		reg [1:0] w, r, d; reg f;
		reg [7:0] c0, c1, c2;
		w = bw; r = br; d = bd; f = fresh; c0 = cnt0; c1 = cnt1; c2 = cnt2;
		if (publish) begin                        // the machine's swap goes first (never while pinned)
			if (w == 0) c0 = rows_end; else if (w == 1) c1 = rows_end; else c2 = rows_end;
			if (f) dbg_drops <= dbg_drops + 1'd1;
			{w, r} = {r, w}; f = 1;
		end
		if (swap_pt && pinned) begin              // previews: roles held, D or P shown
			d_lat <= show_p_next ? pp : d; dcnt <= show_p_next ? prows : cnt_of(d, c0, c1, c2);
		end else if (swap_pt) begin
			if (f) begin {d, r} = {r, d}; f = 0; end
			else dbg_repeats <= dbg_repeats + 1'd1;
			d_lat <= d; dcnt <= cnt_of(d, c0, c1, c2);
		end
		bw <= w; br <= r; bd <= d; fresh <= f; cnt0 <= c0; cnt1 <= c1; cnt2 <= c2;
		if (clr) begin
			bw <= 0; br <= 1; bd <= 2; fresh <= 0; cnt0 <= 0; cnt1 <= 0; cnt2 <= 0;
			d_lat <= 2; dcnt <= 0; dbg_drops <= 0; dbg_repeats <= 0;
		end
	end

	// ------------------------------------------------------------------
	// frame writer
	reg        hs_q = 0, vs_q = 0, hb_q = 0;
	reg [6:0]  colu_d = 0;
	reg [8:0]  ln = 0;                            // line within the frame (0 = VSYNC rose)
	reg [7:0]  px = 0;                            // visible pixel
	reg [8:0]  wstart = 16, wauto = 16;
	reg span_valid = 0;
	reg auto_acquired = 0;                       // first position uses three matching complete frames
	reg [8:0]  vb0 = 0, vb1 = 0, pvb0 = 0, pvb1 = 0; reg vb_seen = 0; reg [4:0] stable = 0;
	reg [23:0] wword = 0;                         // pixels 0-2 of the current word
	reg        pub_req = 0;
	// write FIFO: 8 entries of {addr, data}
	reg [52:0] fifo [0:7];
	reg [2:0]  f_wp = 0, f_rp = 0; reg [3:0] f_n = 0;
	wire       f_push; wire [52:0] f_din; wire f_pop;
	wire       sd_wr_ack;

	wire [8:0] wrow = ln - wstart;
	wire       in_win = ln >= wstart && wrow < 240;
	// a line starts with horizontal blank (TIA count 0); a game writes VSYNC
	// after WSYNC, a few colour clocks later, so the VSYNC line is line 0
	wire       ln_inc = tick && hbl && !hb_q;
	wire       vs_rise = tick && vsyn && !vs_q;
	wire       wdog = tick && ln == 9'd320;
	wire       f_end = vs_rise || wdog;
	reg        skip = 0;                          // the frame being captured is dropped (resync)
	wire       f_valid = !skip && (vs_rise ? ln >= 9'd200 : 1'b1);  // the watchdog always ends a frame
	wire       pix_t = tick && !hbl && px < 160;
	assign f_push = pix_t && px[1:0] == 2'd3 && in_win;
	assign f_din = {3'b000, bw, wrow[7:0], 2'b00, px[7:2], 1'b0, colu_d, wword};

	function [8:0] std_start(input [3:0] v);
		case (v) 2: std_start = 24; 3: std_start = 20; 4: std_start = 12; 5: std_start = 8; default: std_start = 16; endcase
	endfunction
	wire [8:0] vb_mid = ({1'b0, vb0} + {1'b0, vb1} + 10'd1) >> 1;
	wire [8:0] wmax = ln > 9'd244 ? ln - 9'd240 : 9'd4;
	wire [8:0] wcalc = vb_mid < 9'd124 ? 9'd4 : (vb_mid - 9'd120 > wmax ? wmax : vb_mid - 9'd120);

	wire span_same = span_valid && vb_seen && vb0 == pvb0 && vb1 == pvb1;
	wire auto_update = span_same && (auto_acquired ? stable == 5'd29 : stable >= 5'd1);

	always @(posedge clk) begin
		frame_evt <= 0;
		if (tick) begin
			hs_q <= hsyn; vs_q <= vsyn; hb_q <= hbl; colu_d <= colu;
			if (hbl) px <= 0;
			else if (px < 160) begin
				px <= px + 1'd1;
				case (px[1:0])
				0: wword[7:0] <= {1'b0, colu_d};
				1: wword[15:8] <= {1'b0, colu_d};
				2: wword[23:16] <= {1'b0, colu_d};
				default: ;
				endcase
				if (px == 0 && !vbl) begin
					if (!vb_seen) vb0 <= ln;
					vb1 <= ln; vb_seen <= 1;
				end
			end
			if (ln_inc) ln <= ln + 1'd1;
		end
		if (f_push && pub_req) dbg_early <= dbg_early + 1'd1;
		if (f_end) begin
			ln <= 0; vb_seen <= 0; skip <= 0;
			span_valid <= f_valid && vb_seen;
			if (!f_valid) stable <= 0;
			if (f_valid) begin
				dbg_flen <= ln; dbg_vb0 <= vb0; dbg_vb1 <= vb1;
				rows_end <= ln <= wstart ? 8'd0 : (ln - wstart > 240 ? 8'd240 : ln - wstart);
				pub_req <= 1; frame_evt <= 1;
				// Acquire the initial span promptly; later moves keep the long
				// stability filter so changing gameplay spans do not cause jitter.
				if (auto_update) begin wauto <= wcalc; auto_acquired <= 1; end
				if (span_same) begin
					if (stable != 5'd29) stable <= stable + 1'd1;
				end else stable <= 0;
				pvb0 <= vb0; pvb1 <= vb1;
				wstart <= vpos == 0 ? (auto_update ? wcalc : wauto)
				                    : std_start(vpos);
			end
		end
		if (publish) pub_req <= 0;
		dbg_wstart <= wstart;
		// after a load the machine is somewhere else in its frame: start
		// counting again and publish nothing until the next VSYNC (the
		// screen keeps the last complete frame)
		if (resync) begin ln <= 0; vb_seen <= 0; skip <= 1; vs_q <= 1; end
		if (clr) begin
			ln <= 0; pub_req <= 0; wstart <= std_start(vpos); wauto <= 16; auto_acquired <= 0; span_valid <= 0; stable <= 0; vb_seen <= 0;
			dbg_early <= 0;
		end
	end
	// the frame is published once every write before it has been acked
	assign publish = pub_req && f_n == 0 && !clr && !pinned;

	// FIFO
	assign f_pop = sd_wr_ack && !pw_go;
	always @(posedge clk) begin
		if (f_push && f_n != 8) begin fifo[f_wp] <= f_din; f_wp <= f_wp + 1'd1; end
		if (f_push && f_n == 8) dbg_ovf <= dbg_ovf + 1'd1;
		if (f_pop) f_rp <= f_rp + 1'd1;
		f_n <= f_n + (f_push && f_n != 8) - f_pop;
		if (rst) begin f_wp <= 0; f_rp <= 0; f_n <= 0; dbg_ovf <= 0; end
	end
	wire [52:0] f_head = fifo[f_rp];

	// ------------------------------------------------------------------
	// SDRAM
	wire        sd_rd_ack, sd_rd_valid, sd_rd_done; wire [7:0] rd_col; wire [31:0] rd_data;
	reg         rd_req = 0; reg [12:0] rd_row = 0;
	// the read port is shared with the previews (pr_go: their request, pr_own:
	// their burst); the line reader sees only its own acks and data
	wire        rd_ack = sd_rd_ack && !pr_go, rd_valid = sd_rd_valid && !pr_own;
	tl_sdram #(.RD_WORDS(40), .RD_NEG(RD_NEG)) sdram (
		.clk(clk), .rst(rst), .init_done(dbg_init),
		.wr_req(pw_go || f_n != 0), .wr_addr(pw_go ? pw_addr : f_head[52:32]), .wr_data(pw_go ? pw_word : f_head[31:0]),
		.wr_be(4'hF), .wr_ack(sd_wr_ack),
		.rd_req(pr_go || rd_req), .rd_row(pr_go ? pr_row : rd_row), .rd_ack(sd_rd_ack), .rd_valid(sd_rd_valid), .rd_col(rd_col),
		.rd_data(rd_data), .rd_done(sd_rd_done),
		.sdram_clk(sdram_clk), .sdram_cke(sdram_cke), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n),
		.sdram_cas_n(sdram_cas_n), .sdram_we_n(sdram_we_n), .sdram_addr(sdram_addr), .sdram_ba(sdram_ba),
		.sdram_dqm(sdram_dqm), .sdram_dq(sdram_dq));

	// ------------------------------------------------------------------
	// geometry
	wire        m_str = vid_opt[2], m_fill = vid_opt[0] & ~vid_opt[2];
	wire        tall = m_str | m_fill, smooth = ~vid_opt[1];
	wire [10:0] x0 = m_str ? 11'd0 : m_fill ? 11'd112 : 11'd192;
	wire [10:0] pw = m_str ? 11'd1024 : m_fill ? 11'd800 : 11'd640;
	wire [9:0]  y0 = (m_str | m_fill) ? 10'd0 : 10'd60;
	wire [9:0]  ph = (m_str | m_fill) ? 10'd600 : 10'd480;
	function [7:0] row_of(input [9:0] n, input tall);    // n < ph
		row_of = tall ? ({14'd0, n} * 24'd26215) >> 16 : n >> 1;   // x 2/5 or x 1/2
	endfunction

	// line reader: early in line y (hx == 8), fetch the last row line y+1
	// needs (a Smooth blend line needs its row and the next, so the next is
	// fetched a line early; the two halves of the line buffer still suffice:
	// rows go 2k, 2k, 2k|2k+1, 2k+1, 2k+1). The row arithmetic depends only
	// on vy, so it is pipelined over the first clocks of the line.
	// Two copies of the line buffer, written alike: one read each per clock.
	reg  [31:0] lbuf [0:127];                     // {half, col[5:0]}: two rows of 40 words
	reg  [31:0] lbuf2 [0:127];
	// each word's first pixel, alone: the column after a word's last pixel
	// (two copies, one per row read)
	reg  [6:0]  fpx [0:127], fpx2 [0:127];
	reg         blank0 = 1, blank1 = 1;           // that half shows black
	reg  [9:0]  ny = 0, nrel = 0; reg n_in = 0, n_first = 0, n_in2 = 0, n_first2 = 0;
	reg  [7:0]  nrow = 0, prow = 0, nrow1 = 0;    // rows of lines ny, ny - 1, ny + 1
	reg  [7:0]  nlast = 0, plast = 0;             // the last row each needs
	reg         nblend = 0, l_blend = 0;          // line ny / this line is a blend line
	reg         rd_half = 0;
	always @(posedge clk) begin
		ny <= vy == 639 ? 10'd0 : vy + 1'd1;
		nrel <= ny - y0; n_in <= ny >= y0 && ny - y0 < ph;
		n_first <= nrel == 0;
		nrow <= row_of(nrel, tall);
		prow <= row_of(nrel - 1'd1, tall);
		nrow1 <= row_of(nrel + 1'd1, tall);
		nblend <= tall && smooth && !nrow[0] && nrow1 != nrow;
		nlast <= nrow + (tall && smooth && !nrow[0] && nrow1 != nrow);
		plast <= prow + (tall && smooth && !prow[0] && nrow != prow);
		n_in2 <= n_in; n_first2 <= n_first;
		if (hx == H_LAST) l_blend <= nblend && n_in2;
	end
	always @(posedge clk) begin
		if (rd_ack) rd_req <= 0;
		if (hx == 8 && n_in2 && (n_first2 || nlast != plast)) begin
			if (nlast >= dcnt) begin
				if (nlast[0]) blank1 <= 1; else blank0 <= 1;
			end else begin
				rd_req <= 1; rd_row <= {3'b000, d_lat, nlast}; rd_half <= nlast[0];
				if (nlast[0]) blank1 <= 0; else blank0 <= 0;
			end
		end
		if (rd_valid) begin lbuf[{rd_half, rd_col[5:0]}] <= rd_data; lbuf2[{rd_half, rd_col[5:0]}] <= rd_data;
			fpx[{rd_half, rd_col[5:0]}] <= rd_data[6:0]; fpx2[{rd_half, rd_col[5:0]}] <= rd_data[6:0];
		end
		if (rst) begin rd_req <= 0; blank0 <= 1; blank1 <= 1; end
	end

	// scaler (stage 0: hx/vy)
	wire [10:0] xrel = hx - x0;
	wire [9:0]  yrel = vy - y0;
	wire        on0 = hx >= x0 && xrel < pw && vy >= y0 && yrel < ph;
	wire [7:0]  srow = row_of(yrel, tall);
	wire [15:0] x5 = xrel * 14'd5;                // Stretch: column = x5 / 32, x5 % 32 the position in it
	reg  [7:0]  col1 = 0, row1 = 0; reg on1 = 0; reg [1:0] hw1 = 0; reg bl_row1 = 0;
	reg  [6:0]  la2 = 0, lc2 = 0, fa2 = 0, fc2 = 0; reg [1:0] bs2 = 0, bs3 = 0, h2 = 0, h3 = 0; reg v2 = 0, v3 = 0;
	reg         on2 = 0, on3 = 0;
	reg  [3:0]  bl2 = 0, bl3 = 0;                 // samples a, b, c, d show black
	reg  [31:0] wa3 = 0, wc3 = 0; reg [6:0] fa3 = 0, fc3 = 0;
	function os(input [7:0] r, input [7:0] c);    // hidden overscan
		os = vid_opt[3] && (r < 8 || r >= 232 || c < 8 || c >= 152);
	endfunction
	function [6:0] sel(input [31:0] w, input [1:0] b);
		sel = b == 0 ? w[6:0] : b == 1 ? w[14:8] : b == 2 ? w[22:16] : w[30:24];
	endfunction
	wire [7:0] row1n = row1 + 1'd1, col1n = col1 + 1'd1;
	wire       hb1 = row1[0] ? blank1 : blank0, hb1n = row1n[0] ? blank1 : blank0;
	always @(posedge clk) begin
		// 1: source column; the weights
		col1 <= m_str ? x5 >> 5 : m_fill ? (xrel * 25'd13108) >> 16 : xrel >> 2;
		row1 <= srow; on1 <= on0;
		bl_row1 <= l_blend;
		hw1 <= !(m_str && smooth) || x5[4:2] != 3'b111 ? 2'd0 :   // the pixel ends past the column (x5 % 32 >= 28)
		       x5[1:0] == 0 ? 2'd1 : x5[1:0] == 3 ? 2'd3 : 2'd2;  // the next column's share: 1/5, 2/5, 3/5, 4/5 in quarters
		// 2: line-buffer addresses (this row and the next, this word and the
		// next word's first pixel), what shows black
		la2 <= {row1[0], col1[7:2]}; lc2 <= {row1n[0], col1[7:2]};
		fa2 <= {row1[0], col1[7:2] + 6'd1}; fc2 <= {row1n[0], col1[7:2] + 6'd1};
		bs2 <= col1[1:0]; h2 <= hw1; v2 <= bl_row1; on2 <= on1;
		bl2 <= {hb1n || os(row1n, col1n) || col1n >= 160, hb1n || os(row1n, col1),
		        hb1 || os(row1, col1n) || col1n >= 160, hb1 || os(row1, col1)};
		// 3: line-buffer data
		wa3 <= lbuf[la2]; wc3 <= lbuf2[lc2]; fa3 <= fpx[fa2]; fc3 <= fpx2[fc2];
		bs3 <= bs2; h3 <= h2; v3 <= v2; on3 <= on2; bl3 <= bl2;
		// 4: the pixels
		pix   <= bl3[0] ? 7'd0 : sel(wa3, bs3);
		pix_b <= bl3[1] ? 7'd0 : bs3 == 3 ? fa3 : sel(wa3, bs3 + 2'd1);
		pix_c <= bl3[2] ? 7'd0 : sel(wc3, bs3);
		pix_d <= bl3[3] ? 7'd0 : bs3 == 3 ? fc3 : sel(wc3, bs3 + 2'd1);
		pix_h <= h3; pix_v <= v3;
		pix_on <= on3;
	end

	// ------------------------------------------------------------------
	// save-state previews (docs/STATES.md 12.2)
	// pst: idle, acquiring (FIFO and publication draining), waiting for the
	// swap of a fresh frame, pinned. disp (pinned): 0 D shown, 1 switching to
	// P, 2 P shown, 3 switching to D (then settling: the line reader's last
	// read of P done before P is writable again).
	localparam S_IDLE = 0, S_DRAIN = 1, S_SWAP = 2, S_PIN = 3;
	reg  [1:0] pst = S_IDLE, disp = 0;
	reg        rel = 0;                           // release once back on D
	reg        settle = 0;                        // switched to D, waiting for the reader
	reg        dropped = 0;                       // stream bytes refused since the last command
	reg        fr_seen = 0;                       // the swap of a fresh frame happened (S_SWAP)
	wire       writable = pinned && disp == 0 && !settle;
	// P only once its last write has landed: the same condition the state
	// machine uses to call it shown
	assign     show_p_next = disp == 2 || (disp == 1 && !pw_go && !pw_due);
	// the machine stays stopped while previews own the buffers (a session
	// closing or a resume releases them, which can take a frame boundary)
	assign     pv_hold = pst != S_IDLE;
	// the picture: offset -> row, column (offset < 38,400 = 240 x 160)
	function [7:0] div160(input [15:0] o);        // (o / 32) / 5, exact here
		div160 = ({16'd0, o[15:5]} * 27'd13108) >> 16;
	endfunction
	wire [15:0] ra = creg_addr - 16'h4000;
	wire [7:0]  r_row = div160(ra);
	wire [7:0]  r_col = ra - {r_row, 7'd0} - {r_row, 5'd0};   // ra - row x 160
	wire [23:0] so = st_addr - 24'h500000;
	wire [7:0]  s_row = div160(so[15:0]);
	wire [7:0]  s_col = so[15:0] - {s_row, 7'd0} - {s_row, 5'd0};
	wire        in_win_r = creg_addr >= 16'h4000 && creg_addr < 16'hD600;
	wire        in_regs = creg_addr >= 16'h0D12 && creg_addr <= 16'h0D16;
	// row cache: the last fetched row of the picture (40 words, LUT RAM)
	(* syn_ramstyle = "distributed_ram" *) reg [31:0] rc [0:39];   // LUT RAM: block RAM is full
	reg  [7:0]  rc_row = 0; reg rc_ok = 0;
	reg         r_pend = 0;                       // a register read waits for a fetch
	reg  [7:0]  r_prow = 0, r_pcol = 0;
	reg  [31:0] rc_q = 0; reg rc_rd = 0; reg [1:0] rc_b = 0;
	reg         r_ans = 0;                        // the fetched row is in: answer the waiting read
	reg         pq_push, pq_pop;                  // this clock's queue moves (blocking: counted at the end)
	reg  [23:0] sw = 0;                           // stream bytes 0-2 of the word being gathered
	always @(posedge clk) begin
		pv_ack <= 0;
		rc_rd <= 0;
		r_ans <= 0;
		pq_push = 0; pq_pop = 0;
		// register accesses
		if (creg_req && in_regs) begin
			pv_ack <= 1; pv_rd <= 0;
			case (creg_addr[3:0])
			4'h2: begin
				pv_rd <= {6'd0, disp};
				if (creg_we) begin
					dropped <= 0;
					case (creg_wdata[1:0])
					2'd0: if (pst != S_IDLE) rel <= 1;
					2'd1: if (pst == S_IDLE && pv_engaged) begin pst <= S_DRAIN; fr_seen <= 0; end
					2'd2: if (pinned && (disp == 1 || disp == 2)) disp <= 3;
					2'd3: if (writable) disp <= 1;     // shown once the last write has landed (show_p_next)
					endcase
				end
			end
			4'h3: pv_rd <= {2'd0, dropped, writable, disp == 1 || disp == 3 || rel, disp == 2, pinned, pst == S_DRAIN || pst == S_SWAP};
			4'h4: pv_rd <= drows;
			4'h6: begin pv_rd <= prows; if (creg_we && pinned && writable) prows <= creg_wdata > 8'd240 ? 8'd240 : creg_wdata; end
			default: ;
			endcase
		end
		// picture reads (pinned): rows past the count are black
		if (creg_req && in_win_r && !creg_we) begin
			if (!pinned || r_row >= drows) begin pv_ack <= 1; pv_rd <= 0; end
			else if (rc_ok && rc_row == r_row) begin rc_q <= rc[r_col[7:2]]; rc_b <= r_col[1:0]; rc_rd <= 1; end
			else begin r_pend <= 1; r_prow <= r_row; r_pcol <= r_col; end
		end else if (creg_req && in_win_r) pv_ack <= 1;   // writes ignored
		if (rc_rd) begin pv_ack <= 1; pv_rd <= {1'b0, rc_b == 0 ? rc_q[6:0] : rc_b == 1 ? rc_q[14:8] : rc_b == 2 ? rc_q[22:16] : rc_q[30:24]}; end
		// a fetch: only while the line reader is not asking, in the middle of a
		// line (it asks at hx == 8), one at a time
		if (r_pend && !pr_go && !pr_own && !rd_req && hx >= 64 && hx < 1200) begin
			pr_go <= 1; pr_row <= {3'b000, pd, r_prow}; rc_ok <= 0;
		end
		if (pr_go && sd_rd_ack) begin pr_go <= 0; pr_own <= 1; end
		if (pr_own && sd_rd_valid) rc[rd_col[5:0]] <= rd_data;
		if (pr_own && sd_rd_done) begin
			pr_own <= 0; rc_ok <= 1; rc_row <= r_prow;
			if (r_pend) begin r_pend <= 0; r_ans <= 1; end
		end
		if (r_ans) begin rc_q <= rc[r_pcol[7:2]]; rc_b <= r_pcol[1:0]; rc_rd <= 1; end
		// stream writes into P: bytes 0-2 gathered in sw, byte 3 completes the
		// word (the word in flight, pw_word, is never touched)
		if (st_wr && st_addr[23:20] == 4'h5) begin
			if (writable && so < 24'd38400) begin
				if (so[1:0] != 2'd3) sw[8 * so[1:0] +: 8] <= {1'b0, st_data[6:0]};
				else if (pq_n == 3'd4) dropped <= 1;
				else begin
					pq[pq_wp] <= {3'b000, pp, s_row, 2'b00, s_col[7:2], 1'b0, st_data[6:0], sw};
					pq_wp <= pq_wp + 1'd1; pq_push = 1;
				end
			end else dropped <= 1;
		end
		if (pw_due && !pw_go && f_n == 0) begin
			pw_go <= 1; {pw_addr, pw_word} <= pq[pq_rp]; pq_rp <= pq_rp + 1'd1; pq_pop = 1;
		end
		if (pw_go && sd_wr_ack) pw_go <= 0;
		pq_n <= pq_n + pq_push - pq_pop;
		// acquire
		case (pst)
		S_DRAIN: if (f_n == 0 && !pub_req) begin
			if (fresh) pst <= S_SWAP;
			else begin pst <= S_PIN; pinned <= 1; pd <= bd; pp <= br; drows <= cnt_of(bd, cnt0, cnt1, cnt2); disp <= 0; settle <= 0; rc_ok <= 0; end
		end
		S_SWAP: if (!fresh) begin pst <= S_PIN; pinned <= 1; pd <= bd; pp <= br; drows <= cnt_of(bd, cnt0, cnt1, cnt2); disp <= 0; settle <= 0; rc_ok <= 0; end
		default: ;
		endcase
		// frame boundaries: the roles block switches d_lat at swap_pt
		if (pinned && swap_pt) begin
			if (disp == 1 && !pw_go && !pw_due) disp <= 2;
			else if (disp == 1) ;                     // a write still landing: next boundary
			if (disp == 3) begin disp <= 0; settle <= 1; end
		end
		if (settle && hx == 0 && vy == 602 && !rd_req && !pr_own) settle <= 0;   // the reader is past P
		// release: back on D (and settled), no fetch or write outstanding
		if (rel && pinned) begin
			if (disp == 1 || disp == 2) disp <= 3;
			else if (disp == 0 && !settle && !pw_go && !pw_due && !pr_go && !pr_own) begin
				pinned <= 0; pst <= S_IDLE; rel <= 0; r_pend <= 0; rc_ok <= 0;   // the cache belongs to this acquire only
			end
		end else if (rel && !pinned && !pr_go && !pr_own) begin pst <= S_IDLE; rel <= 0; rc_ok <= 0; end
		// the session ended, or a load was committed (resync): release
		if ((!pv_engaged || resync) && pst != S_IDLE) rel <= 1;
		if (clr || rst) begin
			pst <= S_IDLE; pinned <= 0; disp <= 0; rel <= 0; settle <= 0; r_pend <= 0; rc_ok <= 0;
			pq_wp <= 0; pq_rp <= 0; pq_n <= 0;
		end
	end

	// latency: publish -> first pixel of the window's row 0 on screen
	always @(posedge clk) begin
		if (publish) begin lat_on <= 1; lat_c <= 0; lat_shown <= 0; end
		else if (lat_on) begin
			lat_c <= lat_c + 1'd1;
			if (swap_pt && fresh) lat_shown <= 1;
			if (lat_shown && hx == x0 && vy == y0) begin dbg_lat <= lat_c; lat_on <= 0; end
		end
		if (clr) begin lat_on <= 0; dbg_lat <= 0; end
	end
endmodule

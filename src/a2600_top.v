// tangLoader Atari 2600 core (core id 0x03), Tang Nano 20K.
//
// The machine is upstream A2600Nano's (upstream/a2600nano, GPL-3.0); this is
// the tangLoader wrapper around it:
//   docs/VIDEO.md      display mode 1502 x 640 (59.92 Hz), machine clock locked
//                      to it, frames in SDRAM, sound
//   docs/CARTRIDGE.md  load contract, cartridge types, status, messages,
//                      controls
//   docs/MEMORY_BUDGET.md
//
// Clocks: one PLL. 288 MHz (DVI serial), 57.6 MHz pixel clock (CLKDIV 5):
// shell, video, SDRAM, everything but the machine and USB/I2S; the machine
// clock is the pixel clock gated by DQCE (a26_clock); 48 MHz USB and I2S.
//
// Core registers (docs/CARTRIDGE.md, ../tangLoader docs/CORE_PROTOCOL.md):
//   0xB00        picture: [0] fill 4:3, [1] sharp, [2] stretch, [3] hide overscan
//   0xB04-0xB07  media length (written while held)
//   0xB20-0xB3F  failure message, NUL-terminated (read-only)
//   0xB40-0xB53  debug (read-only): B40/41 frame length, B42/43 VBLANK-off
//                first line, B44/45 last line, B46/47 window start, B48-B4A
//                latency (pixel clocks, publish -> row 0 on screen), B4C drops,
//                B4D repeats, B4E early writes, B4F FIFO overflows,
//                B50 {.., aligned, running, sdram ready}, B51 cartridge type,
//                B52 Superchip
//   0xD00-0xD5F, 0x1000-0x10FF, 0x2000-0x287F  save states (a26_machine,
//                docs/STATES.md section 11.1); 0xD12-0xD16, 0x4000-0xD5FF and
//                stream 0x500000 their previews (a26_video, section 12);
//                0x3800-0x39FF the previews' palette (i*4: R, G, B, 0)
//   0xE00-0xEBF / 0xEC0+  core options (tl_coreopt)
// core_status: [0] running, [1] cannot run, [3:2] reason (1 no length,
//   2 too large, 3 type not supported), [12:8] cartridge type in use.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

module a2600_top (
	input        sys_clk,
	output [5:0] led,
	output       i2s_bclk, i2s_lrclk, i2s_din, pa_en,
	output       sd_clk, inout sd_cmd, input sd_dat0, output sd_dat1, sd_dat2, sd_dat3,
	inout        usb_dp, usb_dn,
	input        tck_pad_i, tms_pad_i, tdi_pad_i, output tdo_pad_o,
	output       tmds_clk_p, tmds_clk_n, output [2:0] tmds_d_p, tmds_d_n,
	// in-package SDRAM
	output        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_cas_n, O_sdram_ras_n, O_sdram_wen_n,
	inout  [31:0] IO_sdram_dq,
	output [10:0] O_sdram_addr,
	output [1:0]  O_sdram_ba,
	output [3:0]  O_sdram_dqm
);
	localparam H_TOT = 1502, V_TOT = 640;

	// ---- clocks
	wire hclk5, clk48, vlock, pclk;
	rPLL #(
		.FCLKIN("27"), .DYN_IDIV_SEL("false"), .IDIV_SEL(2), .DYN_FBDIV_SEL("false"), .FBDIV_SEL(31),
		.DYN_ODIV_SEL("false"), .ODIV_SEL(2), .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
		.CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
		.CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
		.DYN_SDIV_SEL(6), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"), .DEVICE("GW2AR-18C")
	) pll_video (
		.CLKIN(sys_clk), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0), .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
		.PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0), .CLKOUT(hclk5), .LOCK(vlock), .CLKOUTP(), .CLKOUTD(clk48), .CLKOUTD3()
	);
	wire clock_ready, rst, rst48;
	tl_pll_qualify lock_start (.ref_clk(sys_clk), .pll_lock(vlock), .ready(clock_ready));
	CLKDIV #(.DIV_MODE("5"), .GSREN("false")) div5 (.CLKOUT(pclk), .HCLKIN(hclk5), .RESETN(clock_ready), .CALIB(1'b0));
	tl_domain_reset #(.HOLD_CYCLES(256)) pixel_reset (.clk(pclk), .async_reset(!clock_ready), .reset(rst));
	tl_domain_reset usb_reset (.clk(clk48), .async_reset(!clock_ready || rst), .reset(rst48));


	// ---- shell
	wire        rom_wr; wire [23:0] rom_addr; wire [7:0] rom_data; wire [23:0] core_ctrl;
	wire        creg_req, creg_we; wire [15:0] creg_addr; wire [7:0] creg_wdata; wire creg_ack; wire [7:0] creg_rdata;
	wire        menu_req; wire [15:0] pad1, pad2; reg [15:0] core_status = 0;
	tl_shell #(.RESETTABLE(1), .CORE_ID(8'h03), .FILT(4), .CLK_KHZ(57600)) shell (
		.rst(rst), .clk(pclk), .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
		.sd_clk(sd_clk), .sd_mosi(sd_cmd), .sd_cs_n(sd_dat3), .sd_miso(sd_dat0),
		.rom_wr(rom_wr), .rom_addr(rom_addr), .rom_data(rom_data), .rom_ready(1'b1),
		.core_ctrl(core_ctrl), .core_status(core_status), .core_info({pad2, pad1}), .menu_req(menu_req),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(creg_ack), .creg_rdata(creg_rdata));
	assign sd_dat1 = 1'b1, sd_dat2 = 1'b1;
	wire hold = core_ctrl[0], pause = core_ctrl[1], menu_on = core_ctrl[2];

	// ---- platform register blocks
	wire usb_ack, aud_ack, osd_ack, co_ack; wire [7:0] usb_rd, aud_rd, osd_rd, co_rd;
	tl_usb_port #(.RESETTABLE(1)) usb (.rst(rst), .clk(pclk), .clk48(clk48), .rst48(rst48), .usb_dp(usb_dp), .usb_dn(usb_dn),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(usb_ack), .creg_rdata(usb_rd), .pad1(pad1), .pad2(pad2));
	tl_hotkeys #(.CLK_HZ(57600000), .RESETTABLE(1)) hk (.rst(rst), .clk(pclk), .pad1(pad1), .pad2(pad2), .menu_req(menu_req));
	wire [4:0] level; wire mute;
	tl_audio_ctl actl (.clk(pclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(aud_ack), .creg_rdata(aud_rd), .vol_up(1'b0), .vol_down(1'b0), .level(level), .mute(mute));
	// options (docs/CARTRIDGE.md, docs/VIDEO.md); the two '~' ones are
	// per-game (the S3 keeps them per ROM): option 4 Cart type, 5 Cart RAM
	wire [63:0] opt;
	tl_coreopt #(.NOPT(6),
		.DESC({"TO2\nLeft difficulty=B,A\nRight difficulty=B,A\nTV type=Color,B&W\nVertical pos=Auto,Std,-8,-4,+4,+8\n",
		       "~Cart type=Auto,4K,2K,F8,F6,F4,FE,E0,3F,DPC,FA,CV,UA,E7,F0,32in1\n~Cart RAM=Auto,On,Off\n"})) copt (
		.clk(pclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(co_ack), .creg_rdata(co_rd), .opt(opt));

	// ---- the load contract (docs/CARTRIDGE.md)
	reg [31:0] media_len = 0;
	reg [3:0]  vid_opt = 0;
	wire       clr;                                 // hold rising (a26_clock)
	wire       rom_byte = rom_wr && !rom_addr[23];
	wire [4:0] det_bs; wire det_sc;
	detect2600 det (.clk(pclk), .reset(clr), .addr(rom_addr[15:0]), .enable(rom_byte && {8'd0, rom_addr} < media_len),
		.cart_size(media_len), .data(rom_data), .force_bs(det_bs), .sc(det_sc));
	// the cartridge type and RAM in use (the detector's, or the game's
	// override), and whether the file can run (valid when hold falls)
	wire [4:0] fbs; wire sc; wire [1:0] reason; wire [3:0] msg_now;
	a26_cartsel csel (.det_bs(det_bs), .det_sc(det_sc), .media_len(media_len), .o_type(opt[19:16]), .o_ram(opt[23:20]),
		.bs(fbs), .sc(sc), .reason(reason), .msg(msg_now));
	wire       can_run = reason == 2'd0;
	reg        can_run_r = 0;                       // to a26_clock: registered (it reads it at release only)
	always @(posedge pclk) can_run_r <= can_run;
	// what the machine is told about the cartridge: latched at release (its
	// reset is still held for 64 machine clocks then), and re-registered on
	// the machine clock below so its decode paths are machine-clock paths
	reg  [4:0] bs_l = 0; reg sc_l = 0; reg [16:0] rs_l = 0; reg [1:0] reason_l = 0; reg cant_l = 0; reg [3:0] msg_l = 0; reg hold_q = 0;
	always @(posedge pclk) begin
		hold_q <= hold;
		if (hold && !hold_q) begin cant_l <= 0; reason_l <= 0; msg_l <= 0; end
		if (!hold && hold_q) begin
			bs_l <= fbs; sc_l <= sc; rs_l <= media_len[16:0]; reason_l <= reason; cant_l <= !can_run; msg_l <= msg_now;
		end
	end

	// ---- machine clock and reset sequence
	wire ce_run, due, ce, freeze, realign, tick, mreset, running, aligned, frame_evt;
	reg [10:0] hx = 0; reg [9:0] vy = 0;
	wire pv_hold;                                   // a26_video: previews still own the frame buffers
	a26_clock mclock (.clk(pclk), .rst(rst), .hold(hold), .can_run(can_run_r), .pause(pause), .freeze(freeze | pv_hold), .realign(realign),
		.frame_evt(frame_evt), .hx(hx), .vy(vy), .ce(ce_run), .due(due), .tick(tick), .mreset(mreset), .clr(clr),
		.running(running), .aligned(aligned));
	wire mclk;
	DQCE gate (.CLKIN(pclk), .CE(ce), .CLKOUT(mclk));
	reg [4:0] bs_m = 0; reg sc_m = 0; reg [16:0] rs_m = 0;
	always @(posedge mclk) begin bs_m <= bs_l; sc_m <= sc_l; rs_m <= rs_l; end

	// ---- cartridge ROM (64 KB): written by the stream while held, read by the machine
	reg [7:0] rom [0:65535];
	always @(posedge pclk) if (rom_byte && rom_addr[23:16] == 0) rom[rom_addr[15:0]] <= rom_data;
	wire [15:0] rom_a; reg [7:0] rom_q = 0;
	always @(posedge mclk) rom_q <= rom[rom_a];

	// ---- controls (docs/CARTRIDGE.md "Controls and the console's switches")
	// pads hidden from the game while the in-game menu has them, and until
	// every button is up afterwards
	reg pad_block = 0;
	always @(posedge pclk)
		if (pause) pad_block <= 1;
		else if ((pad1 | pad2) == 16'h0) pad_block <= 0;
	wire [15:0] p1 = pad_block ? 16'h0 : pad1, p2 = pad_block ? 16'h0 : pad2;
	// Start (Game Reset) and Select (Game Select): held back 100 ms, since
	// both together are the platform hotkey (a26_switches)
	wire game_reset, game_select;
	a26_switches sw (.clk(pclk), .st(p1[11] | p2[11]), .se(p1[10] | p2[10]), .game_reset(game_reset), .game_select(game_select));
	// every input of the machine, registered on the pixel clock and then on
	// the machine clock (in_m, in a26_machine), so the machine's own paths
	// from them are machine-clock paths: {p2 RLDU F2 F, p1 RLDU F2 F, reset,
	// select, colour, dif R, dif L}
	reg [17:0] in_p = 0;
	always @(posedge pclk) in_p <= {~p2[3], ~p2[2], ~p2[1], ~p2[0], ~p2[5], ~p2[4],
	                                ~p1[3], ~p1[2], ~p1[1], ~p1[0], ~p1[5], ~p1[4],
	                                ~game_reset, ~game_select, opt[11:8] == 0, opt[4], opt[0], 1'b0};

	// ---- the machine (upstream A2601top) with its save-state engine
	wire vsyn, hsyn, hbl, vbl; wire [6:0] colu; wire [3:0] aud0, aud1;
	wire ss_ack; wire [7:0] ss_rd; wire ss_engaged; wire pv_ack; wire [7:0] pv_rd;
	a26_machine machine (
		.pclk(pclk), .mclk(mclk), .due(due), .ce_run(ce_run), .ce(ce), .freeze(freeze), .realign(realign), .engaged_o(ss_engaged),
		.hold(hold), .pause(pause), .running(running), .can_run(!cant_l), .mreset(mreset),
		.crc_clr(clr), .crc_wr(rom_byte && {8'd0, rom_addr} < media_len), .crc_addr(rom_addr[16:0]), .crc_data(rom_data),
		.bs_l(bs_l), .sc_l(sc_l),
		.in_p(in_p), .bs_m(bs_m), .sc_m(sc_m), .rs_m(rs_m), .rom_a(rom_a), .rom_q(rom_q),
		.vsyn(vsyn), .hsyn(hsyn), .hbl(hbl), .vbl(vbl), .colu(colu), .aud0(aud0), .aud1(aud1),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(ss_ack), .creg_rdata(ss_rd));

	// ---- screen timing: 1502 x 640, 1024 x 600 visible (docs/VIDEO.md)
	always @(posedge pclk) begin
		hx <= hx == H_TOT - 1 ? 11'd0 : hx + 1'd1;
		if (hx == H_TOT - 1) vy <= vy == V_TOT - 1 ? 10'd0 : vy + 1'd1;
	end

	// ---- picture path
	wire [6:0] pix, pix_b, pix_c, pix_d; wire [1:0] pix_h; wire pix_v, pix_on;
	wire [8:0] d_flen, d_vb0, d_vb1, d_wst; wire [23:0] d_lat; wire [7:0] d_drops, d_reps, d_early, d_ovf; wire d_init;
	a26_video video (.clk(pclk), .rst(rst), .clr(clr), .resync(realign),
		.pv_engaged(ss_engaged), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.pv_ack(pv_ack), .pv_rd(pv_rd), .pv_hold(pv_hold), .st_wr(rom_wr), .st_addr(rom_addr), .st_data(rom_data),
		.tick(tick), .hsyn(hsyn), .vsyn(vsyn), .hbl(hbl), .vbl(vbl),
		.colu(colu), .vpos(opt[15:12]), .frame_evt(frame_evt), .hx(hx), .vy(vy), .vid_opt(vid_opt), .pix(pix), .pix_b(pix_b), .pix_c(pix_c), .pix_d(pix_d), .pix_h(pix_h), .pix_v(pix_v), .pix_on(pix_on),
		.dbg_flen(d_flen), .dbg_vb0(d_vb0), .dbg_vb1(d_vb1), .dbg_wstart(d_wst), .dbg_lat(d_lat),
		.dbg_drops(d_drops), .dbg_repeats(d_reps), .dbg_early(d_early), .dbg_ovf(d_ovf), .dbg_init(d_init),
		.sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n), .sdram_ras_n(O_sdram_ras_n),
		.sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n), .sdram_addr(O_sdram_addr), .sdram_ba(O_sdram_ba),
		.sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq));

	// palette and Smooth mix (stages 5-7, a26_blend), in-game menu window
	// (its colour is valid 2 clocks after its x/y)
	wire [23:0] rgb; wire on7;
	a26_blend #(.PALETTE(`A26_PALETTE_HEX)) blend (.clk(pclk), .a(pix), .b(pix_b), .c(pix_c), .d(pix_d),
		.h(pix_h), .v(pix_v), .on(pix_on), .rgb(rgb), .rgb_on(on7));
	reg [10:0] hx_d [0:4]; reg [9:0] vy_d [0:4];
	integer di;
	always @(posedge pclk) begin
		hx_d[0] <= hx; vy_d[0] <= vy;
		for (di = 1; di < 5; di = di + 1) begin hx_d[di] <= hx_d[di-1]; vy_d[di] <= vy_d[di-1]; end
	end
	wire [15:0] osd_color; wire osd_nodim;
	tl_osd osd (.wclk(pclk), .wr(rom_wr & rom_addr[23]), .waddr(rom_addr[9:0]), .wdata(rom_data),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(osd_ack), .creg_rdata(osd_rd), .pclk(pclk), .x(hx_d[4]), .y(vy_d[4]), .color(osd_color), .nodim(osd_nodim));
	// sync and enable, delayed to stage 7 (and the output register: 8)
	reg [7:0] de_d = 0, hs_d = 0, vs_d = 0;
	always @(posedge pclk) begin
		de_d <= {de_d[6:0], hx < 1024 && vy < 600};
		hs_d <= {hs_d[6:0], !(hx >= 1184 && hx < 1320)};   // negative
		vs_d <= {vs_d[6:0], (vy > 602 || (vy == 602 && hx >= 1184)) && (vy < 608 || (vy == 608 && hx < 1184))};        // positive
	end
	wire [23:0] dim = {1'b0, rgb[23:17], 1'b0, rgb[15:9], 1'b0, rgb[7:1]};
	wire [23:0] pic = on7 ? (menu_on && !osd_nodim ? dim : rgb) : 24'd0;
	reg  [23:0] pix_o = 0;
	always @(posedge pclk)
		pix_o <= menu_on && osd_color[15] ? {osd_color[4:0], 3'd0, osd_color[9:5], 3'd0, osd_color[14:10], 3'd0} : pic;
	gw_dvi_tx dvi (.pclk(pclk), .sclk(hclk5), .rst(rst), .de(de_d[7]), .hs(hs_d[7]), .vs(vs_d[7]),
		.r(pix_o[23:16]), .g(pix_o[15:8]), .b(pix_o[7:0]),
		.tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));

	// ---- sound
	wire [15:0] sample; wire frame_start;
	a26_audio audio (.clk(pclk), .aud0(aud0), .aud1(aud1), .clk48(clk48), .frame_start(frame_start), .sample(sample));
	tl_audio_out aout (.clk48(clk48), .reset(rst48), .level(level), .mute(mute), .left(sample), .right(sample),
		.bclk(i2s_bclk), .lrclk(i2s_lrclk), .data(i2s_din), .frame_start(frame_start));
	assign pa_en = 1'b0;

	// ---- this core's registers
	reg [7:0] msgrom [0:511];
	initial $readmemh(`A26_MSG_HEX, msgrom);
	// the cartridge types' names, 8 bytes each (NUL-padded), by detector code 0-14
	reg [7:0] tname [0:127];
	initial $readmemh(`A26_TYPES_HEX, tname);
	// the palette for save-state previews (0x3800 + i*4: R, G, B, 0)
	(* syn_romstyle = "distributed_rom" *) reg [23:0] prvpal [0:127];   // LUT ROM: block RAM is full
	initial $readmemh(`A26_PALETTE_HEX, prvpal);
	reg my_ack = 0; reg [7:0] my_rd = 0;
	wire [15:0] a = creg_addr;
	always @(posedge pclk) begin
		my_ack <= 0;
		if (creg_req && (a == 16'h0B00 || a[15:2] == 14'h02C1 || a[15:5] == 11'h059 || (a >= 16'h0B40 && a < 16'h0B53) || a[15:9] == 7'h1C)) begin
			my_ack <= 1; my_rd <= 0;
			if (a == 16'h0B00) begin my_rd <= {4'd0, vid_opt}; if (creg_we) vid_opt <= creg_wdata[3:0]; end
			else if (a[15:2] == 14'h02C1) begin
				my_rd <= media_len[8 * a[1:0] +: 8];
				if (creg_we && hold) media_len[8 * a[1:0] +: 8] <= creg_wdata;
			end
			else if (a[15:5] == 11'h059) my_rd <= !cant_l ? 8'd0                             // 12: "File size doesn't fit " + the type
			                                     : msg_l == 4'd12 && a[4:0] >= 5'd22 ? tname[{bs_l[3:0], 3'd0} + a[4:0] - 5'd22]
			                                     : msgrom[{msg_l, a[4:0]}];
			else if (a[15:9] == 7'h1C) my_rd <= a[1:0] == 2'd0 ? prvpal[a[8:2]][23:16] : a[1:0] == 2'd1 ? prvpal[a[8:2]][15:8] :
			                                    a[1:0] == 2'd2 ? prvpal[a[8:2]][7:0] : 8'd0;
			else case (a[7:0])
			8'h40: my_rd <= d_flen[7:0];  8'h41: my_rd <= {7'd0, d_flen[8]};
			8'h42: my_rd <= d_vb0[7:0];   8'h43: my_rd <= {7'd0, d_vb0[8]};
			8'h44: my_rd <= d_vb1[7:0];   8'h45: my_rd <= {7'd0, d_vb1[8]};
			8'h46: my_rd <= d_wst[7:0];   8'h47: my_rd <= {7'd0, d_wst[8]};
			8'h48: my_rd <= d_lat[7:0];   8'h49: my_rd <= d_lat[15:8];  8'h4A: my_rd <= d_lat[23:16];
			8'h4C: my_rd <= d_drops;      8'h4D: my_rd <= d_reps;       8'h4E: my_rd <= d_early; 8'h4F: my_rd <= d_ovf;
			8'h50: my_rd <= {5'd0, aligned, running, d_init};
			8'h51: my_rd <= {3'd0, bs_l};
			8'h52: my_rd <= {7'd0, sc_l};
			default: my_rd <= 0;
			endcase
		end
		if (hold && !hold_q) media_len <= 0;
	end
	assign creg_ack = usb_ack | aud_ack | osd_ack | co_ack | my_ack | ss_ack | pv_ack;
	assign creg_rdata = usb_ack ? usb_rd : aud_ack ? aud_rd : osd_ack ? osd_rd : co_ack ? co_rd : ss_ack ? ss_rd : pv_ack ? pv_rd : my_rd;

	always @(posedge pclk) core_status <= {3'd0, bs_l, 4'd0, reason_l, cant_l, running};
	assign led = ~{d_init, aligned, running, pause, hold, cant_l};
endmodule

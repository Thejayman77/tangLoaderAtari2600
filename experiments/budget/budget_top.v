// Memory/logic budget build for the tangLoader Atari 2600 core (docs/MEMORY_BUDGET.md).
// NOT the core: measurement scaffolding, wired end to end so synthesis keeps
// everything a real core would have. The platform fabric (shell, USB, hotkeys,
// in-game menu window, volume + I2S, core options, DVI), the upstream machine
// (A2601top) on a gated colour clock, the cartridge ROM, a frame buffer written
// by the TIA and read by the 1024x600 output, the OSD overlay and sound.
//
// Defines (budget.tcl from run.sh): FB_BUFS (1 or 2 frame buffers; 0 = a two-row line
// buffer only, as with the frame in SDRAM), ROM_KB.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.

`ifndef FB_BUFS
`define FB_BUFS 1
`endif
`ifndef ROM_KB
`define ROM_KB 32
`endif

module budget_top (
	input        sys_clk,
	output [5:0] led,
	output       i2s_bclk, i2s_lrclk, i2s_din, pa_en,
	output       sd_clk, inout sd_cmd, input sd_dat0, output sd_dat1, sd_dat2, sd_dat3,
	inout        usb_dp, usb_dn,
	input        tck_pad_i, tms_pad_i, tdi_pad_i, output tdo_pad_o,
	output       tmds_clk_p, tmds_clk_n, output [2:0] tmds_d_p, tmds_d_n
);
	localparam ROM_BYTES = `ROM_KB * 1024;
	localparam FB_W = 160, FB_H = 240, FB_PIX = FB_W * FB_H;

	// ---- clocks: 288 MHz serial, 57.6 MHz pixel + shell, 48 MHz USB/I2S (the NES core's PLL)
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
	CLKDIV #(.DIV_MODE("5"), .GSREN("false")) div5 (.CLKOUT(pclk), .HCLKIN(hclk5), .RESETN(vlock), .CALIB(1'b0));
	reg [7:0] rcnt = 0;
	always @(posedge pclk) if (!(&rcnt)) rcnt <= rcnt + 1'd1;
	wire rst = ~&rcnt;
	reg [2:0] r48 = 3'b111;
	always @(posedge clk48) r48 <= {r48[1:0], rst};

	// ---- shell (pclk)
	wire        rom_wr; wire [23:0] rom_addr; wire [7:0] rom_data; wire [23:0] core_ctrl;
	wire        creg_req, creg_we; wire [15:0] creg_addr; wire [7:0] creg_wdata; wire creg_ack; wire [7:0] creg_rdata;
	wire        menu_req; wire [15:0] pad1, pad2; reg [15:0] core_status = 0;
	tl_shell #(.CORE_ID(8'h03), .FILT(4), .CLK_KHZ(57600)) shell (
		.clk(pclk), .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
		.sd_clk(sd_clk), .sd_mosi(sd_cmd), .sd_cs_n(sd_dat3), .sd_miso(sd_dat0),
		.rom_wr(rom_wr), .rom_addr(rom_addr), .rom_data(rom_data), .rom_ready(1'b1),
		.core_ctrl(core_ctrl), .core_status(core_status), .core_info({pad2, pad1}), .menu_req(menu_req),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(creg_ack), .creg_rdata(creg_rdata));
	assign sd_dat1 = 1'b1, sd_dat2 = 1'b1;

	// ---- register blocks
	wire usb_ack, aud_ack, osd_ack, co_ack; wire [7:0] usb_rd, aud_rd, osd_rd, co_rd;
	tl_usb_port usb (.clk(pclk), .clk48(clk48), .rst48(r48[2]), .usb_dp(usb_dp), .usb_dn(usb_dn),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(usb_ack), .creg_rdata(usb_rd), .pad1(pad1), .pad2(pad2));
	tl_hotkeys #(.CLK_HZ(57600000)) hk (.clk(pclk), .pad1(pad1), .pad2(pad2), .menu_req(menu_req));
	wire [4:0] level; wire mute;
	tl_audio_ctl actl (.clk(pclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(aud_ack), .creg_rdata(aud_rd), .vol_up(1'b0), .vol_down(1'b0), .level(level), .mute(mute));
	wire [63:0] opt;
	tl_coreopt #(.NOPT(3), .DESC("TO1\nLeft difficulty=B,A\nRight difficulty=B,A\nTV type=Color,B&W\n")) copt (
		.clk(pclk), .creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(co_ack), .creg_rdata(co_rd), .opt(opt));
	// 0xB00 picture options, 0xB04-0xB07 media length
	reg [3:0] vid_opt = 0; reg [31:0] media_len = 0; reg my_ack = 0; reg [7:0] my_rd = 0;
	always @(posedge pclk) begin
		my_ack <= 0;
		if (creg_req && (creg_addr == 16'h0B00 || creg_addr[15:2] == 14'h02C1)) begin
			my_ack <= 1;
			case (creg_addr[3:0])
			4'h0: begin my_rd <= {4'd0, vid_opt}; if (creg_we) vid_opt <= creg_wdata[3:0]; end
			4'h4: begin my_rd <= media_len[7:0];   if (creg_we) media_len[7:0]   <= creg_wdata; end
			4'h5: begin my_rd <= media_len[15:8];  if (creg_we) media_len[15:8]  <= creg_wdata; end
			4'h6: begin my_rd <= media_len[23:16]; if (creg_we) media_len[23:16] <= creg_wdata; end
			4'h7: begin my_rd <= media_len[31:24]; if (creg_we) media_len[31:24] <= creg_wdata; end
			default: my_rd <= 0;
			endcase
		end
	end

	// ---- display timing (pclk): 1024x600, H 1536, V 624 (the NES core's mode)
	reg [10:0] hx = 0; reg [9:0] vy = 0;
	always @(posedge pclk) begin
		hx <= hx == 1535 ? 11'd0 : hx + 1'd1;
		if (hx == 1535) vy <= vy == 623 ? 10'd0 : vy + 1'd1;
	end
	wire [15:0] osd_color;
	tl_osd osd (.wclk(pclk), .wr(rom_wr & rom_addr[23]), .waddr(rom_addr[9:0]), .wdata(rom_data),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(osd_ack), .creg_rdata(osd_rd), .pclk(pclk), .x(hx), .y(vy), .color(osd_color), .nodim());
	assign creg_ack = usb_ack | aud_ack | osd_ack | co_ack | my_ack;
	assign creg_rdata = usb_ack ? usb_rd : aud_ack ? aud_rd : osd_ack ? osd_rd : co_ack ? co_rd : my_rd;

	// ---- colour clock: exact average 3.579545 MHz from pclk, gated glitch-free (whole machine)
	reg [31:0] ph = 0; reg ce = 0;
	wire pause = core_ctrl[1];
	always @(posedge pclk) begin
		{ce, ph} <= {1'b0, ph} + 33'd266910255;
		if (pause) ce <= 0;
	end
	wire mclk;
	DQCE gate (.CLKIN(pclk), .CE(ce), .CLKOUT(mclk));

	// ---- cartridge ROM: written by the shell stream (pclk), read by the machine (mclk)
	reg [7:0] rom [0:ROM_BYTES-1];
	always @(posedge pclk) if (rom_wr && !rom_addr[23] && rom_addr < ROM_BYTES) rom[rom_addr[$clog2(ROM_BYTES)-1:0]] <= rom_data;
	wire [15:0] rom_a; reg [7:0] rom_do = 0;
	always @(posedge mclk) rom_do <= rom[rom_a[$clog2(ROM_BYTES)-1:0]];

	// ---- the machine
	wire vsyn, hsyn, hbl, vbl; wire [6:0] colu; wire [3:0] aud0, aud1; wire [4:0] fbs; wire sc;
	reg [1:0] rst_m = 2'b11;
	always @(posedge mclk) rst_m <= {rst_m[0], core_ctrl[0]};
	detect2600 det (.clk(pclk), .reset(core_ctrl[0] & ~rom_wr), .addr(rom_addr[15:0]), .enable(rom_wr & ~rom_addr[23]),
		.cart_size(media_len), .data(rom_data), .force_bs(fbs), .sc(sc));
	A2601top machine (
		.reset(rst_m[1]), .clk(mclk), .vid_clk(mclk), .aud0(aud0), .aud1(aud1),
		.O_VSYNC(vsyn), .O_HSYNC(hsyn), .O_HBLANK(hbl), .O_VBLANK(vbl), .O_VIDEO_R(), .O_VIDEO_G(), .O_VIDEO_B(), .O_COLU(colu),
		.p1_l(~pad1[2]), .p1_r(~pad1[3]), .p1_u(~pad1[0]), .p1_d(~pad1[1]), .p1_f(~pad1[4]), .p1_f2(1'b1),
		.p2_l(~pad2[2]), .p2_r(~pad2[3]), .p2_u(~pad2[0]), .p2_d(~pad2[1]), .p2_f(~pad2[4]), .p2_f2(1'b1),
		.f_paddle_ena12(1'b0), .f_paddle_ena34(1'b0),
		.p_1(1'b1), .paddle_1(8'd0), .p_2(1'b1), .paddle_2(8'd0), .p_3(1'b1), .paddle_3(8'd0), .p_4(1'b1), .paddle_4(8'd0),
		.p_type(2'b00), .p_start(~pad1[11]), .p_select(~pad1[10]), .p_color(~opt[8]),
		.sc(sc), .force_bs(fbs), .rom_a(rom_a), .rom_do(rom_do), .rom_size(media_len[16:0]),
		.pause(1'b0), .pal(1'b0), .p_dif({opt[4], opt[0]}), .decomb(1'b0));

	// ---- frame buffer: the TIA writes 160 x 240 colour indices (mclk), the screen reads them (pclk)
	reg [7:0] cx = 0; reg [8:0] cy = 0; reg ohs = 0, ovs = 0; reg wbuf = 0;
	always @(posedge mclk) begin
		ohs <= hsyn; ovs <= vsyn;
		cx <= (hsyn & ~ohs) ? 8'd0 : cx + 1'd1;
		if (hsyn & ~ohs) cy <= cy + 1'd1;
		if (vsyn & ~ovs) begin cy <= 0; wbuf <= ~wbuf; end
	end
	wire [8:0] wy = cy - 9'd30;
	wire fb_we = cx >= 68 && cx < 228 && wy < FB_H;
`ifdef FB_LINES
	// FB_BUFS 0: the frame lives elsewhere (SDRAM); only a two-row line buffer here
	wire [16:0] fb_wa = {wy[0], 8'd0} + (cx - 8'd68);
	reg [6:0] fb [0:511];
	always @(posedge mclk) if (fb_we) fb[fb_wa[8:0]] <= colu;
`else
	wire [16:0] fb_wa = wy * FB_W + (cx - 8'd68);
	reg [6:0] fb [0:`FB_BUFS*FB_PIX-1];
	always @(posedge mclk) if (fb_we) fb[(`FB_BUFS > 1 && wbuf) ? fb_wa + FB_PIX : fb_wa] <= colu;
`endif
	// 640 x 480 picture in the middle: 4 screen pixels per TIA pixel across, 2 lines per row
	wire [10:0] px = hx - 11'd192; wire [9:0] py = vy - 10'd60;
	wire in_pic = hx >= 192 && hx < 832 && vy >= 60 && vy < 540;
	reg [6:0] fb_q = 0;
`ifdef FB_LINES
	wire [16:0] fb_ra = {~py[1], 8'd0} + px[9:2];
	always @(posedge pclk) fb_q <= fb[fb_ra[8:0]];
`else
	wire [16:0] fb_ra = py[9:1] * FB_W + px[9:2];
	always @(posedge pclk) fb_q <= fb[(`FB_BUFS > 1 && ~wbuf) ? fb_ra + FB_PIX : fb_ra];
`endif
	// NTSC palette: 128 entries (a formula here; the real core uses the TIA table)
	reg [23:0] pal [0:127];
	integer i;
	initial for (i = 0; i < 128; i = i + 1) pal[i] = {i[6:3] * 8'd15, i[2:0] * 8'd36, (8'd255 - i[6:3] * 8'd15)};
	reg [23:0] rgb = 0; reg [2:0] pic_d = 0; reg [15:0] osd_d = 0;
	always @(posedge pclk) begin
		pic_d <= {pic_d[1:0], in_pic};
		rgb <= pal[fb_q];
	end
	wire [23:0] dim = {1'b0, rgb[23:17], 1'b0, rgb[15:9], 1'b0, rgb[7:1]};
	wire [23:0] pix = osd_color[15] ? {osd_color[4:0], 3'd0, osd_color[9:5], 3'd0, osd_color[14:10], 3'd0}
	                : pic_d[2] ? (core_ctrl[2] ? dim : rgb) : 24'd0;
	gw_dvi_tx dvi (.pclk(pclk), .sclk(hclk5), .rst(rst), .de(hx < 1024 && vy < 600), .hs(hx >= 1184 && hx < 1320),
		.vs(vy >= 603 && vy < 609), .r(pix[23:16]), .g(pix[15:8]), .b(pix[7:0]),
		.tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));

	// ---- sound: the TIA's two 4-bit channels (mclk) -> 16-bit (clk48)
	reg [4:0] mix = 0;
	always @(posedge mclk) mix <= aud0 + aud1;
	reg [4:0] m1 = 0, m2 = 0;
	always @(posedge clk48) begin m1 <= mix; m2 <= m1; end
	tl_audio_out aout (.clk48(clk48), .reset(r48[2]), .level(level), .mute(mute), .left({1'b0, m2, 10'd0}),
		.right({1'b0, m2, 10'd0}), .bclk(i2s_bclk), .lrclk(i2s_lrclk), .data(i2s_din), .frame_start());
	assign pa_en = 1'b0;

	always @(posedge pclk) core_status <= {11'd0, fbs == 5'd31, vid_opt[0], 1'b0, fbs > 5'd20, media_len != 0};
	assign led = ~{rst, pause, core_ctrl[0], fbs[2:0]};
endmodule

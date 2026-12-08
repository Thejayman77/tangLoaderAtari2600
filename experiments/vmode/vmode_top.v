// Display-mode test core (docs/VIDEO.md, "Display mode"): 1024x600 visible
// at the 57.6 MHz pixel clock with a different blanking (H_TOT x V_TOT from
// defines.v), to see whether the test monitor takes a fixed ~59.92 Hz mode as
// smoothly as the platform's 60 Hz ones, and when switching cores.
// Picture: a 32-pixel bar moving 8 pixels per frame (any repeated or dropped
// frame shows as a hitch), a slow bar (1 pixel per frame), a frame counter in
// binary blocks, and a 1-pixel white border at the visible edges. Shell + USB
// + hotkeys, core id 0xF1: Home or Select+Start goes back to the menu.
//
// Copyright (C) 2026 JSJ Designs LLC. GPLv3.
module vmode_top (
	input        sys_clk,
	output [5:0] led,
	output       i2s_bclk, i2s_lrclk, i2s_din, pa_en,
	output       sd_clk, inout sd_cmd, input sd_dat0, output sd_dat1, sd_dat2, sd_dat3,
	inout        usb_dp, usb_dn,
	input        tck_pad_i, tms_pad_i, tdi_pad_i, output tdo_pad_o,
	output       tmds_clk_p, tmds_clk_n, output [2:0] tmds_d_p, tmds_d_n
);
	localparam H_ACT = 1024, H_FP = 160, H_SYNC = 136, H_TOT = `H_TOT;
	localparam V_ACT = 600,  V_FP = 3,   V_SYNC = 6,   V_TOT = `V_TOT;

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

	// shell, USB, hotkeys (no in-game menu: the hotkey loads the menu core)
	wire creg_req, creg_we, creg_ack; wire [15:0] creg_addr; wire [7:0] creg_wdata, creg_rdata;
	wire menu_req; wire [15:0] pad1, pad2; wire [23:0] core_ctrl;
	tl_shell #(.CORE_ID(8'hF1), .FILT(4), .CLK_KHZ(57600)) shell (
		.clk(pclk), .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
		.sd_clk(sd_clk), .sd_mosi(sd_cmd), .sd_cs_n(sd_dat3), .sd_miso(sd_dat0),
		.rom_wr(), .rom_addr(), .rom_data(), .rom_ready(1'b1),
		.core_ctrl(core_ctrl), .core_status(16'h0001), .core_info({H_TOT[15:0], V_TOT[15:0]}), .menu_req(menu_req),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(creg_ack), .creg_rdata(creg_rdata));
	assign sd_dat1 = 1'b1, sd_dat2 = 1'b1;
	tl_usb_port usb (.clk(pclk), .clk48(clk48), .rst48(r48[2]), .usb_dp(usb_dp), .usb_dn(usb_dn),
		.creg_req(creg_req), .creg_we(creg_we), .creg_addr(creg_addr), .creg_wdata(creg_wdata),
		.creg_ack(creg_ack), .creg_rdata(creg_rdata), .pad1(pad1), .pad2(pad2));
	tl_hotkeys #(.CLK_HZ(57600000)) hk (.clk(pclk), .pad1(pad1), .pad2(pad2), .menu_req(menu_req));
	assign i2s_bclk = 0, i2s_lrclk = 0, i2s_din = 0, pa_en = 0;

	// timing
	reg [10:0] hc = 0; reg [9:0] vc = 0; reg [15:0] frames = 0;
	always @(posedge pclk) begin
		if (hc == H_TOT - 1) begin
			hc <= 0;
			if (vc == V_TOT - 1) begin vc <= 0; frames <= frames + 1'd1; end
			else vc <= vc + 1'd1;
		end else hc <= hc + 1'd1;
	end
	// picture
	wire [10:0] fast_x = {frames[7:0], 3'd0};           // 8 px per frame, wraps at 2048
	wire [9:0]  slow_x = frames[9:0];                   // 1 px per frame
	wire border = hc == 0 || hc == H_ACT - 1 || vc == 0 || vc == V_ACT - 1;
	wire fast = vc >= 120 && vc < 280 && hc - fast_x < 32;
	wire slow = vc >= 320 && vc < 400 && (hc - {1'b0, slow_x}) < 16;
	wire [3:0] bit_i = hc[9:6];                         // 16 blocks of 64 px: the frame counter
	wire cnt = vc >= 460 && vc < 500 && hc[5:0] > 3 && frames[4'd15 - bit_i];
	wire grid = vc >= 540 && vc < 590 && (hc[4] ^ vc[4]);
	reg [23:0] pix = 0; reg de = 0, hs = 0, vs = 0;
	always @(posedge pclk) begin
		de <= hc < H_ACT && vc < V_ACT;
		hs <= !(hc >= H_ACT + H_FP && hc < H_ACT + H_FP + H_SYNC);  // negative, as the menu core
		vs <= vc >= V_ACT + V_FP && vc < V_ACT + V_FP + V_SYNC;     // positive
		pix <= border ? 24'hFFFFFF : fast ? 24'hFFD040 : slow ? 24'h40C0FF : cnt ? 24'h60FF60 : grid ? 24'h404040 : 24'h101828;
	end
	gw_dvi_tx dvi (.pclk(pclk), .sclk(hclk5), .rst(rst), .de(de), .hs(hs), .vs(vs), .r(pix[23:16]), .g(pix[15:8]), .b(pix[7:0]),
		.tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));
	assign led = ~{frames[5], 5'd0};
endmodule

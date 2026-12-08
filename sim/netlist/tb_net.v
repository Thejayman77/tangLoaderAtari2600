// Gowin netlist check (sim/netlist/run.sh): the machine (A2601top) as Gowin
// synthesizes it, simulated with Icarus and Gowin's primitive library, the
// test cartridge, no save-state activity. Writes one line per clock.
`timescale 1ns/1ps
module tbn;
  reg clk = 0, reset = 1;
  reg [7:0] rom [0:4095];
  wire [15:0] rom_a; reg [7:0] rom_do = 0;
  wire vs, hs, hb, vb; wire [6:0] colu; wire [3:0] a0, a1;
  initial $readmemh("test.hex", rom);
  always #1 clk = ~clk;
  always @(posedge clk) rom_do <= rom[rom_a[11:0]];
  initial begin #130 reset = 0; end
  A2601top m (.reset(reset), .clk(clk), .vid_clk(clk), .aud0(a0), .aud1(a1),
    .O_VSYNC(vs), .O_HSYNC(hs), .O_HBLANK(hb), .O_VBLANK(vb), .O_VIDEO_R(), .O_VIDEO_G(), .O_VIDEO_B(), .O_COLU(colu),
    .p1_l(1'b1), .p1_r(1'b1), .p1_u(1'b1), .p1_d(1'b1), .p1_f(1'b1), .p1_f2(1'b1),
    .p2_l(1'b1), .p2_r(1'b1), .p2_u(1'b1), .p2_d(1'b1), .p2_f(1'b1), .p2_f2(1'b1),
    .f_paddle_ena12(1'b0), .f_paddle_ena34(1'b0),
    .p_1(1'b1), .paddle_1(8'd0), .p_2(1'b1), .paddle_2(8'd0), .p_3(1'b1), .paddle_3(8'd0), .p_4(1'b1), .paddle_4(8'd0),
    .p_type(2'b00), .p_start(1'b1), .p_select(1'b1), .p_color(1'b1),
    .sc(1'b0), .force_bs(5'd0), .rom_a(rom_a), .rom_do(rom_do), .rom_size(17'd4096),
    .pause(1'b0), .pal(1'b0), .p_dif(2'b11), .decomb(1'b0),
    .ss_en(1'b0), .ss_i(1'b0), .ss_o(), .ssm_clk(clk), .ssm_we(1'b0), .ssm_a(12'd0), .ssm_d(8'd0), .ssm_q());
  GSR GSR (.GSRI(1'b1));
  integer cyc = 0, f;
  initial f = $fopen("net.trc", "w");
  always @(posedge clk) begin
    cyc = cyc + 1;
    $fwrite(f, "%0d %h %h %b%b%b%b %h %h\n", cyc, rom_a, colu, vs, hs, hb, vb, a0, a1);
    if (cyc == `NCYC) begin $fclose(f); $finish; end
  end
endmodule

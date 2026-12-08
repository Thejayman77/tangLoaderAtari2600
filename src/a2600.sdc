// tangLoader Atari 2600 core. 288 MHz serial, 57.6 MHz pixel (shell, video,
// SDRAM), 48 MHz USB/I2S. docs/VIDEO.md "Clocks, crossings".
create_clock -name sys_clk -period 37.04 [get_nets {sys_clk}]
create_clock -name hclk5 -period 3.472 [get_nets {hclk5}]
create_generated_clock -name pclk -source [get_nets {hclk5}] -divide_by 5 [get_nets {pclk}]
create_clock -name clk48 -period 20.833 [get_nets {clk48}]
// The machine clock is the pixel clock gated by DQCE: an edge every 16 or 17
// pixel clocks, always on a pixel-clock edge. As a /16 generated clock, paths
// inside the machine get 16 pixel-clock periods (true: edges are never closer)
// and paths between it and the pixel clock get one pixel-clock period.
create_generated_clock -name mclk -source [get_nets {pclk}] -divide_by 16 [get_nets {mclk}]
// clk48 meets the pixel clock only through tl_usb_port's and a26_audio's
// handshakes and quasi-static settings.
set_clock_groups -asynchronous -group [get_clocks {pclk hclk5 mclk}] -group [get_clocks {clk48}] -group [get_clocks {sys_clk}]
set_false_path -to [get_pins {dvi/ch*.ser10/RESET}]

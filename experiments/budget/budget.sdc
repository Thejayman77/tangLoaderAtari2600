// Budget build (experiments/budget). 288 MHz serial, 57.6 MHz pixel/shell, 48 MHz USB/I2S.
create_clock -name sys_clk -period 37.04 [get_nets {sys_clk}]
create_clock -name hclk5 -period 3.472 [get_nets {hclk5}]
create_generated_clock -name pclk -source [get_nets {hclk5}] -divide_by 5 [get_nets {pclk}]
create_clock -name clk48 -period 20.833 [get_nets {clk48}]
// The machine clock is pclk gated to one pulse every 16 or 17 pclk periods
// (exact average 3.579545 MHz): paths inside it get 16 periods.
create_generated_clock -name mclk -source [get_nets {pclk}] -divide_by 16 [get_nets {mclk}]
set_clock_groups -asynchronous -group [get_clocks {pclk hclk5 mclk}] -group [get_clocks {clk48}] -group [get_clocks {sys_clk}]
set_false_path -to [get_pins {dvi/ch*.ser10/RESET}]

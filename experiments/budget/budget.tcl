# gw_sh script for the budget build. Arguments: repo root, build dir, tangLoader root, FB_BUFS, ROM_KB.
set root  [lindex $argv 0]
set build [lindex $argv 1]
set tl    [lindex $argv 2]
set_device GW2AR-LV18QN88C8/I7 -name GW2AR-18 -device_version C
add_file -type verilog $build/defines.v
add_file -type cst $root/experiments/budget/budget.cst
add_file -type sdc $root/experiments/budget/budget.sdc
add_file -type verilog $root/experiments/budget/budget_top.v
foreach f {
    fabric/shell/tl_shell.v
    fabric/usb/vendor/usbh_crc5.v fabric/usb/vendor/usbh_crc16.v fabric/usb/vendor/usbh_sie.v fabric/usb/vendor/usb_fs_phy.v
    fabric/usb/tl_usb.v fabric/usb/tl_usb_port.v
    fabric/audio/gw_i2s_tx.v fabric/audio/tl_audio_out.v fabric/audio/tl_audio_ctl.v
    fabric/hotkeys/tl_hotkeys.v fabric/osd/tl_osd.v fabric/coreopt/tl_coreopt.v fabric/video/gw_dvi_tx.v
} { add_file -type verilog $tl/$f }
foreach f {
    t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd
    TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd TIA/audio_argh2600.vhd TIA/TIA.vhd
    A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd
} { add_file -type vhdl $root/upstream/a2600nano/$f }
add_file -type verilog $root/upstream/a2600nano/detect2600.sv
set_option -synthesis_tool gowinsynthesis
set_option -top_module budget_top
set_option -verilog_std sysv2017
set_option -vhdl_std vhd2008
set_option -include_path $build
set_option -rw_check_on_ram 1
set_option -place_option 2
set_option -use_mspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_i2c_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -print_all_synthesis_warning 1
set_option -output_base_name budget
run all

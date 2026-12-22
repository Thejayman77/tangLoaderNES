# gw_sh script for the tangLoader NES build. Arguments: repo root, build dir, tangLoader root.
# File list = NESTang v0.12 build.tcl (nano20k) minus the 720p HDMI path, the
# old text display and the pad controllers, plus jsj/.
set root  [lindex $argv 0]
set build [lindex $argv 1]
set tl    [lindex $argv 2]

set_device GW2AR-LV18QN88C8/I7 -name GW2AR-18 -device_version C

add_file -type verilog $build/config.v
add_file -type cst     $root/jsj/tl_nes/tl_nes.cst
add_file -type sdc     $root/jsj/tl_nes/tl_nes.sdc

if {[info exists ::env(HDMI_AUDIO)] && $::env(HDMI_AUDIO) eq "1"} {
    foreach unit {packet_picker packet_assembler audio_sample_packet audio_clock_regeneration_packet
                  audio_info_frame auxiliary_video_information_info_frame source_product_description_info_frame tmds_channel} {
        add_file -type verilog $root/src/hdmi2/$unit.sv
    }
    add_file -type verilog $tl/fabric/video/gw_hdmi_tx.sv
}

# JSJ
add_file -type verilog $root/jsj/rtl/gw_dvi_tx.v
add_file -type verilog $root/jsj/rtl/nes_audio_i2s.v
add_file -type verilog $root/jsj/rtl/nes_video.sv
add_file -type verilog $root/jsj/tl_nes/tl_nes_ss.sv
add_file -type verilog $root/jsj/tl_nes/tl_nes_top.sv

# tangLoader platform fabric (shell, USB input block)
foreach f {
    fabric/reset/tl_reset.v fabric/shell/tl_shell.v fabric/shell/tl_stream_cdc.v
    fabric/usb/vendor/usbh_crc5.v fabric/usb/vendor/usbh_crc16.v
    fabric/usb/vendor/usbh_sie.v fabric/usb/vendor/usb_fs_phy.v
    fabric/usb/tl_usb.v fabric/usb/tl_usb_port.v
    fabric/audio/gw_i2s_tx.v fabric/audio/tl_audio_out.v fabric/audio/tl_audio_ctl.v
    fabric/hotkeys/tl_hotkeys.v fabric/osd/tl_osd.v fabric/save/tl_save_mirror.v
} {
    add_file -type verilog $tl/$f
}

# NESTang (licensed North American mappers only: no misc/Namco/Sachen/JYCompany boards, see src/cart.sv)
foreach f {
    src/apu.v src/autofire.v src/cart.sv src/compat.v src/dpram.v
    src/game_loader.v
    src/mappers/generic.sv
    src/mappers/MMC1.sv src/mappers/MMC2.sv src/mappers/MMC3.sv
    src/mappers/MMC5.sv src/mappers/Sunsoft.sv
    src/nes.v src/ppu.v src/sdram_nes.v
    src/t65/T65.v src/t65/T65_ALU.v src/t65/T65_MCode.v src/t65/T65_Pack.v
} {
    add_file -type verilog $root/$f
}

set_option -synthesis_tool gowinsynthesis
set_option -include_path $root/jsj/tl_nes
set_option -top_module tl_nes_top
set_option -verilog_std sysv2017
set_option -rw_check_on_ram 1
set_option -place_option 2
set_option -use_mspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_i2c_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -multi_boot 1
set_option -print_all_synthesis_warning 1
set_option -output_base_name tl_nes
run all

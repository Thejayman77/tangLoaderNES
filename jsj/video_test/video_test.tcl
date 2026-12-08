# gw_sh script for the video timing test. Arguments: repository root, build dir.
set root [lindex $argv 0]
set build [lindex $argv 1]

set_device GW2AR-LV18QN88C8/I7 -name GW2AR-18 -device_version C

add_file -type verilog $build/defines.v
add_file -type verilog $root/jsj/rtl/gw_dvi_tx.v
add_file -type verilog $root/jsj/video_test/video_test_top.v
add_file -type cst     $root/jsj/video_test/video_test.cst
add_file -type sdc     $build/video_test.sdc

set_option -top_module video_test_top
set_option -verilog_std v2001
set_option -output_base_name video_test
run all

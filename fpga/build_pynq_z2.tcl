set root [file dirname [file dirname [file normalize [info script]]]]
set build [file join $root build pynq-z2]
if {[llength $argv] > 0} { set build [file normalize [lindex $argv 0]] }
set lanes 0
if {[llength $argv] > 1} { set lanes [lindex $argv 1] }
if {$lanes ni {0 1 2 4}} { error "NTT lane count must be 0, 1, 2 or 4." }
set part xc7z020clg400-1
if {[llength $argv] > 2} {
    set_param board.repoPaths [list [file normalize [lindex $argv 2]]]
}
set boards [lsort -dictionary [get_board_parts -quiet -filter {NAME =~ "*:pynq-z2:part0:*"}]]
if {![llength $boards]} { error "Install the PYNQ-Z2 Vivado board files and retry." }
set board [lindex $boards end]
create_project mlkem_pynq $build -part $part
set_property board_part $board [current_project]
set_property target_language Verilog [current_project]

add_files -norecurse [file join $root rtl pkg kyber_pkg.sv]
foreach dir {arith poly hash sample codec kem io} {
    add_files -norecurse [lsort [glob -directory [file join $root rtl $dir] *.sv]]
}
add_files -norecurse [file join $root fpga mlkem_bd.v]
update_compile_order -fileset sources_1

create_bd_design mlkem_overlay
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:* ps]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} $ps
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 {1} CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100.000000} CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1}] $ps

set clk [get_bd_pins ps/FCLK_CLK0]
set reset [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:* reset]
set_property CONFIG.C_EXT_RESET_HIGH 0 $reset
set locked [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* locked]
set_property CONFIG.CONST_VAL 1 $locked
set tied_low [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* tied_low]
set_property CONFIG.CONST_VAL 0 $tied_low
connect_bd_net $clk [get_bd_pins reset/slowest_sync_clk]
connect_bd_net [get_bd_pins ps/FCLK_RESET0_N] [get_bd_pins reset/ext_reset_in]
connect_bd_net [get_bd_pins locked/dout] [get_bd_pins reset/dcm_locked]
connect_bd_net [get_bd_pins tied_low/dout] [get_bd_pins reset/aux_reset_in reset/mb_debug_sys_rst]

set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:* dma]
set_property -dict [list CONFIG.c_include_sg {0} CONFIG.c_addr_width {32} \
    CONFIG.c_sg_length_width {16} CONFIG.c_m_axis_mm2s_tdata_width {64} \
    CONFIG.c_s_axis_s2mm_tdata_width {64} CONFIG.c_m_axi_mm2s_data_width {64} \
    CONFIG.c_m_axi_s2mm_data_width {64}] $dma
create_bd_cell -type module -reference mlkem_bd mlkem
if {$lanes != 0} { set_property CONFIG.NTT_LANES $lanes [get_bd_cells mlkem] }
set control [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:* control]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {2}] $control
set memory [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:* memory]
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1}] $memory

foreach {source target} {
    ps/M_AXI_GP0 control/S00_AXI
    control/M00_AXI mlkem/S_AXI
    control/M01_AXI dma/S_AXI_LITE
    dma/M_AXI_MM2S memory/S00_AXI
    dma/M_AXI_S2MM memory/S01_AXI
    memory/M00_AXI ps/S_AXI_HP0
    dma/M_AXIS_MM2S mlkem/S_AXIS
    mlkem/M_AXIS dma/S_AXIS_S2MM
} {
    connect_bd_intf_net [get_bd_intf_pins $source] [get_bd_intf_pins $target]
}

connect_bd_net $clk [get_bd_pins ps/M_AXI_GP0_ACLK ps/S_AXI_HP0_ACLK \
    control/ACLK control/S00_ACLK control/M00_ACLK control/M01_ACLK \
    memory/ACLK memory/S00_ACLK memory/S01_ACLK memory/M00_ACLK \
    dma/s_axi_lite_aclk dma/m_axi_mm2s_aclk dma/m_axi_s2mm_aclk mlkem/clk]
connect_bd_net [get_bd_pins reset/interconnect_aresetn] [get_bd_pins control/ARESETN memory/ARESETN]
connect_bd_net [get_bd_pins reset/peripheral_aresetn] [get_bd_pins dma/axi_resetn \
    control/S00_ARESETN control/M00_ARESETN control/M01_ARESETN \
    memory/S00_ARESETN memory/S01_ARESETN memory/M00_ARESETN]
connect_bd_net [get_bd_pins reset/peripheral_reset] [get_bd_pins mlkem/rst]
connect_bd_net [get_bd_pins mlkem/irq] [get_bd_pins ps/IRQ_F2P]

assign_bd_address
validate_bd_design
save_bd_design
set bd [get_files mlkem_overlay.bd]
generate_target all $bd
set wrapper [make_wrapper -files $bd -top]
add_files -norecurse $wrapper
set_property top mlkem_overlay_wrapper [current_fileset]
update_compile_order -fileset sources_1
set artifacts [file join $build artifacts]
file mkdir $artifacts
set metadata [open [file join $artifacts build.txt] w]
set fabric_mhz [get_property CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ $ps]
puts $metadata "Vivado [version -short]\nPart $part\nBoard $board\nFabric clock target 100 MHz\nPS fabric clock $fabric_mhz MHz\nNTT lanes $lanes (0 = scalar)"
close $metadata

launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "Vivado synthesis did not complete." }
open_run synth_1
report_utilization -file [file join $artifacts synthesis_utilization.rpt]
close_design

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "Vivado implementation did not complete." }
open_run impl_1

report_utilization -file [file join $artifacts utilization.rpt]
report_timing_summary -report_unconstrained -file [file join $artifacts timing.rpt]
set bitstream [file join [get_property DIRECTORY [get_runs impl_1]] mlkem_overlay_wrapper.bit]
file copy $bitstream [file join $artifacts mlkem.bit]
set handoffs [glob -nocomplain -directory $build */sources_1/bd/mlkem_overlay/hw_handoff/mlkem_overlay.hwh]
if {[llength $handoffs] != 1} { error "Could not locate a unique block-design hardware handoff." }
file copy [lindex $handoffs 0] [file join $artifacts mlkem.hwh]
if {[get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] < 0 ||
    [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]] < 0} {
    error "Setup or hold timing failed. See artifacts/timing.rpt."
}

-- ModelSim/Questasim simulation script for Soft PLL
vlib work
vcom -2008 -work work ../rtl/nco.vhd
vcom -2008 -work work ../rtl/phase_detector.vhd
vcom -2008 -work work ../rtl/loop_filter.vhd
vcom -2008 -work work ../rtl/soft_pll.vhd
vcom -2008 -work work ../sim/soft_pll_tb.vhd
vsim -t 1ps work.soft_pll_tb
add wave -radix unsigned /soft_pll_tb/s_reference_phase
add wave -radix unsigned /soft_pll_tb/s_phase_out
add wave -radix decimal  /soft_pll_tb/s_sine_out
add wave /soft_pll_tb/s_locked
add wave /soft_pll_tb/s_square_out
add wave /soft_pll_tb/s_clk
add wave /soft_pll_tb/s_rst
add wave /soft_pll_tb/s_ref_phase_valid
add wave -radix unsigned /soft_pll_tb/s_ref_phase_inc
add wave /soft_pll_tb/s_ref_enable
run 150 us

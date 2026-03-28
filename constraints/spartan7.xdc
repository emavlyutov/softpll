################################################################################
# spartan7.xdc — Sample Vivado constraints for top entity soft_pll (Spartan-7)
################################################################################
# Add as constraint file in your Vivado project (recommended flow).
#
# Port names match soft_pll entity:
#   clk rst reference_phase ref_phase_valid locked phase_out sine_out square_out
#
# Default generics: G_PHASE_WIDTH=32, G_SINE_WIDTH=12 — adjust bus indices if
# you override generics in the hierarchy wrapper.
################################################################################

##==============================================================================
## Primary clock — 100 MHz, 10 ns period (matches sim/soft_pll_tb ~100 MHz clk)
##==============================================================================
create_clock -period 10.000 -name sys_clk -waveform {0.000 5.000} [get_ports clk]

## If clk comes from Xilinx clocking wizard MMCM pin, use:
## create_generated_clock -name mmcm_clk0 -source [get_pins ...] -divide_by ... [get_ports clk]

##==============================================================================
## I/O timing (examples — uncomment and set real board delays / PCB analysis)
##==============================================================================
## Input arrival relative to sys_clk at input buffer (adjust -max/-min ns):
# set_input_delay  -clock sys_clk -max 2.0 [get_ports {rst ref_phase_valid}]
# set_input_delay  -clock sys_clk -min 0.5 [get_ports {rst ref_phase_valid}]
# set_input_delay  -clock sys_clk -max 2.0 [get_ports {reference_phase[*]}]
# set_input_delay  -clock sys_clk -min 0.5 [get_ports {reference_phase[*]}]

## Output requirement at pins (example load / external setup):
# set_output_delay -clock sys_clk -max 2.0 [get_ports {locked square_out}]
# set_output_delay -clock sys_clk -min 0.5 [get_ports {locked square_out}]
# set_output_delay -clock sys_clk -max 2.0 [get_ports {phase_out[*] sine_out[*]}]
# set_output_delay -clock sys_clk -min 0.5 [get_ports {phase_out[*] sine_out[*]}]

##==============================================================================
## Pin placement & I/O standard — SPI/Bank rules must match your PCB (LVCMOS18/25/33)
## All LOC examples are placeholders: replace with package pin from ug475-like doc.
##==============================================================================
## set_property PACKAGE_PIN E3   [get_ports clk]
## set_property IOSTANDARD LVCMOS33 [get_ports clk]

## set_property PACKAGE_PIN C2   [get_ports rst]
## set_property IOSTANDARD LVCMOS33 [get_ports rst]

## set_property PACKAGE_PIN D5   [get_ports ref_phase_valid]
## set_property IOSTANDARD LVCMOS33 [get_ports ref_phase_valid]

## set_property PACKAGE_PIN K1   [get_ports locked]
## set_property IOSTANDARD LVCMOS33 [get_ports locked]

## set_property PACKAGE_PIN K2   [get_ports square_out]
## set_property IOSTANDARD LVCMOS33 [get_ports square_out]

## Bus ports — Vivado uses VHDL indices in get_ports:
## set_property PACKAGE_PIN xx [get_ports {reference_phase[0]}]
## ... repeat for [1]..[31] with your mapping

## set_property PACKAGE_PIN yy [get_ports {phase_out[0]}]
## ... [31]

## set_property PACKAGE_PIN zz [get_ports {sine_out[0]}]
## ... [11]

##==============================================================================
## Optional: asynchronous interface to reference_phase domain
## If reference_phase is generated in another clock domain, use proper CDC;
## for overly simple boards, designers sometimes false-path the inputs (risky).
##==============================================================================
## set_false_path -from [get_ports {reference_phase[*] ref_phase_valid}]

## If rst is asynchronous at pad but synchronized inside your top-level wrapper,
## still prefer synchronizer + Vivado ASYNC_REG — do not overuse false_path.

################################################################################

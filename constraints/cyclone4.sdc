################################################################################
# cyclone4.sdc — Quartus timing constraints for top soft_pll
################################################################################
# Referenced from cyclone4.qsf: set_global_assignment -name SDC_FILE cyclone4.sdc
################################################################################

create_clock -name sys_clk -period 10.000 [get_ports clk]

## Optional: only if rst is asynchronous at the device pin and you truly need it.
## Prefer synchronous deassertion and in-register reset in RTL instead.
# set_false_path -from [get_ports {rst}]

################################################################################

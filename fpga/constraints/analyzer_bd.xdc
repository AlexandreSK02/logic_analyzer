## Constraints for the "analyzer" Block Design top (analyzer_wrapper), spec
## §6.3. clk_50m / rst_btn_n / LEDs live only in constraints/z7lite.xdc,
## used by sampler_hw_test_top's standalone run -- analyzer_wrapper has no
## such ports, so they must NOT be in this file (would be a critical
## warning: "port does not exist").
##
## probe_in[7:0] pin assignment is the same physical header as z7lite.xdc
## (JP1 GPIO, single-ended LVCMOS33, P-side of each differential pair).

set_property PACKAGE_PIN N17 [get_ports {probe_in[0]}]
set_property PACKAGE_PIN R16 [get_ports {probe_in[1]}]
set_property PACKAGE_PIN T16 [get_ports {probe_in[2]}]
set_property PACKAGE_PIN W18 [get_ports {probe_in[3]}]
set_property PACKAGE_PIN Y18 [get_ports {probe_in[4]}]
set_property PACKAGE_PIN Y16 [get_ports {probe_in[5]}]
set_property PACKAGE_PIN V17 [get_ports {probe_in[6]}]
set_property PACKAGE_PIN W14 [get_ports {probe_in[7]}]
set_property IOSTANDARD LVCMOS33 [get_ports {probe_in[*]}]
set_property PULLDOWN true [get_ports {probe_in[*]}]

## probe_in is asynchronous to aclk by design (sampler.v's 2-FF
## synchronizer, ASYNC_REG-marked first stage) -- exclude it from static
## timing rather than trying to meet setup/hold on an unrelated signal.
set_false_path -from [get_ports {probe_in[*]}]

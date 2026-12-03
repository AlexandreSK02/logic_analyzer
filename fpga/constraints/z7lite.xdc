## MicroPhase Z7-Lite (Zynq-7020, xc7z020clg400-2) -- PL pin constraints
## Source: MicroPhase official Z7-Lite Reference Manual (fpga-docs), pinout confirmed
## identical across the 7010/7020/7030 variants of this board (same PCB).
## https://github.com/MicroPhase/fpga-docs

## ---- PL system clock: 50 MHz crystal ----
set_property PACKAGE_PIN N18 [get_ports clk_50m]
set_property IOSTANDARD LVCMOS33 [get_ports clk_50m]
create_clock -period 20.000 -name clk_50m -waveform {0.000 10.000} [get_ports clk_50m]

## ---- PL push-buttons (active low) ----
set_property PACKAGE_PIN P16 [get_ports rst_btn_n]
set_property IOSTANDARD LVCMOS33 [get_ports rst_btn_n]
set_property PULLUP true [get_ports rst_btn_n]

## ---- PL LEDs (active low) ----
set_property PACKAGE_PIN P15 [get_ports led_heartbeat_n]
set_property IOSTANDARD LVCMOS33 [get_ports led_heartbeat_n]

set_property PACKAGE_PIN U12 [get_ports led_valid_n]
set_property IOSTANDARD LVCMOS33 [get_ports led_valid_n]

## ---- probe_in[7:0]: JP1 GPIO header, P-side of each differential pair used
## as single-ended LVCMOS33 input. Internal pulldown so unconnected probe
## pins read a stable 0 instead of floating.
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

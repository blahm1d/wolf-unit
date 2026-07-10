# Timing-debt path extraction — run via: quartus_sta -t extract_paths.tcl (from the CLONE dir)
# Dumps the real failing setup paths on the main core clock so fixes target measured
# endpoints, not inferred ones (the TMS34010 attribution was debunked — its 4:1 multicycle
# already exists and validates; where the -0.8ns actually lives is what this answers).
project_open Arcade-SmashTV -revision Arcade-SmashTV
create_timing_netlist -model slow
read_sdc
update_timing_netlist

# Top 200 failing setup paths, full detail, machine-parsable panel per path
report_timing -setup -npaths 200 -detail path_only \
    -file timing_debt_paths.txt
# Per-clock summary for the record
report_clock_fmax_summary -file timing_debt_fmax.txt
# Histogram of slack across endpoints (how deep is the tail?)
create_slack_histogram -clock_name {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk} \
    -num_bins 20 -file timing_debt_histogram.txt

project_close

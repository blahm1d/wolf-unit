# SDRAM I/O timing (MT48LC16M16, ~96 MHz). The PLL hierarchy emu|pll|pll_inst|
# altera_pll_i matches this core (emu instantiates `pll pll`); general[1] = outclk_1
# = clk_sdram (the phase-shifted pin clock), general[0] = outclk_0 = clk_sys.
create_generated_clock -name SDRAM_CLK \
  -source [get_pins -compatibility_mode {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  [get_ports {SDRAM_CLK}]

# data access delay (tAC) plus a small margin to allow for propagation delay
set_input_delay -clock SDRAM_CLK -max [expr 6.0 + 0.5] [get_ports {SDRAM_DQ[*]}]

# data output hold time (tOH)
set_input_delay -clock SDRAM_CLK -min 2.5 [get_ports {SDRAM_DQ[*]}]

# data input setup time (tIS)
set_output_delay -clock SDRAM_CLK -max 1.5 [get_ports {SDRAM_A* SDRAM_BA* SDRAM_D* SDRAM_CKE SDRAM_n*}]

# data input hold time (tIH)
set_output_delay -clock SDRAM_CLK -min -0.8 [get_ports {SDRAM_A* SDRAM_BA* SDRAM_D* SDRAM_CKE SDRAM_n*}]

# use proper edges for the timing calculations
set_multicycle_path -setup -end \
  -rise_from [get_clocks {SDRAM_CLK}] \
  -rise_to [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] 2

# Clock domains (PLL outputs): general[0]=clk_sys 96, [1]=clk_sdram 96, [2]=clk_snd 12,
# [3]=clk_cpu 24. The CPU (clk_cpu) crosses to memsys/SDRAM/video (clk_sys) through the
# yunit_mem_cdc 2-FF synchronizers, and the sound board (clk_snd) crosses via the sound-
# latch CDC. Treat the three groups as asynchronous so STA trusts the synchronizers
# instead of trying to close the (inherently multicycle) crossing paths.
set_clock_groups -asynchronous \
  -group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  -group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[2].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  -group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[3].gpll~PLL_OUTPUT_COUNTER|divclk}]

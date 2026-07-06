# SDRAM I/O timing (MT48LC16M16, ~96 MHz). The PLL hierarchy emu|pll|pll_inst|
# altera_pll_i matches this core (emu instantiates `pll pll`); general[1] = outclk_1
# = clk_sdram (the phase-shifted pin clock), general[0] = outclk_0 = clk_sys.
create_generated_clock -name SDRAM_CLK \
  -source [get_pins -compatibility_mode {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  [get_ports {SDRAM_CLK}]

# data access delay (tAC): MT48LC16M16 CAS2 tAC = 6.0 ns (matches jtframe's proven
# MiSTer/MiST SDRAM constraint; Tecmo's extra +0.5 was over-conservative).
set_input_delay -clock SDRAM_CLK -max 6.0 [get_ports {SDRAM_DQ[*]}]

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

# yunit_mem field-engine (RAM/PAL/CMOS) BRAM writes are MULTICYCLE by the FSM: the
# CPU address a_q is latched in M_IDLE and the write happens in M_HFIN, always 3
# states later (M_ACK->M_HR1->M_HR2->M_HFIN), with a_q stable throughout. So the
# a_q -> field-BRAM address/we combinational chain (region decode + hidx adder +
# hval compare, ~12.5 ns) has >=2 whole clk_sys periods available, not 1. Scoped to
# the ram/pal/nvram BRAM cells only (NOT mem_rdata, which is single-cycle). Safe:
# a wrong -to pattern matches nothing and the violation simply persists.
set_multicycle_path -setup -end 2 \
  -from [get_registers {*u_sys|u_mem|a_q[*]}] \
  -to   [get_registers {*u_sys|u_mem|ram_rtl_0* *u_sys|u_mem|pal_rtl_0* *u_sys|u_mem|nvram_rtl_0*}]
set_multicycle_path -hold -end 1 \
  -from [get_registers {*u_sys|u_mem|a_q[*]}] \
  -to   [get_registers {*u_sys|u_mem|ram_rtl_0* *u_sys|u_mem|pal_rtl_0* *u_sys|u_mem|nvram_rtl_0*}]

# The autoerase VRAM sweep is a background op that HOLDS its SDRAM request for many
# cycles (grant-held arbiter), so er_row is stable well before the phy latches the
# address. Scoped from er_row ONLY (NOT the real-time scanout, whose scan_addr
# changes every word), so relaxing er_row -> SDRAM_A is safe.
set_multicycle_path -setup -end 2 \
  -from [get_registers {*u_vram_sdram|er_row[*]}] -to [get_registers {*u_phy|SDRAM_A[*]}]
set_multicycle_path -hold -end 1 \
  -from [get_registers {*u_vram_sdram|er_row[*]}] -to [get_registers {*u_phy|SDRAM_A[*]}]

# DMA blitter setup clipping: regf (WIDTH/HEIGHT/XSTART/YSTART/...) -> width_f/height1
# -> the S_SETUP state decision + width_c/height_c latch (~12 ns). The CPU programs the
# blit registers over many SLOW accesses (24 MHz through yunit_mem_cdc, each access is
# >=8 clk_sys cycles) BEFORE the DMA_COMMAND trigger, and COMMAND -> busy_r -> S_SETUP
# is +2 cycles, so regf is stable >=10 clk_sys cycles before it's used -> multicycle.
# Scoped from regf to the S_SETUP-latched targets only (the per-pixel draw counters
# use REGISTERED width_c/height_c, not regf, so they are unaffected / single-cycle).
set_multicycle_path -setup -end 2 \
  -from [get_registers {*u_sys|u_dma|regf[*][*]}] \
  -to   [get_registers {*u_sys|u_dma|state* *u_sys|u_dma|width_c[*] *u_sys|u_dma|height_c[*]}]
set_multicycle_path -hold -end 1 \
  -from [get_registers {*u_sys|u_dma|regf[*][*]}] \
  -to   [get_registers {*u_sys|u_dma|state* *u_sys|u_dma|width_c[*] *u_sys|u_dma|height_c[*]}]

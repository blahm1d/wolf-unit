// tb_yunit_frame_sdram.sv — Phase 6 W1f integrated gate. Same as tb_yunit_frame but VRAM
// lives in a behavioral SDRAM (USE_SDRAM_VRAM -> vram_sdram_top). ONLY the VRAM path
// differs from the baseline (gfx/ROM/RAM stay internal), so the dumped VRAM must be
// byte-identical to build/vram_dump.hex (the functional baseline) at the same frame.
// Compile with +define+USE_SDRAM_VRAM. Real TMS34010 core -> needs Questa.
`timescale 1ns/1ps
`ifndef VRAM_LAT
 `define VRAM_LAT 4
`endif
module tb_yunit_frame_sdram;
  import tms34010_pkg::*;
  int MAX_CYCLES = 22000000;                 // SDRAM VRAM is multi-cycle -> more cycles/frame
  int BASE       = 18000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  // blitter gfx source (unchanged from tb_yunit_frame)
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00;
  end

  // VRAM SDRAM channel (word-addressed, LATENCY set to a realistic multi-cycle value)
  logic [24:0] vsd_addr; logic [15:0] vsd_din, vsd_dout; logic [1:0] vsd_be; logic vsd_rd, vsd_wr, vsd_ack;
  sdram_model #(.AW(18), .LATENCY(`VRAM_LAT)) u_vram (
    .clk(clk), .rst(rst), .addr(vsd_addr[17:0]), .din(vsd_din), .be(vsd_be),
    .rd(vsd_rd), .wr(vsd_wr), .dout(vsd_dout), .ack(vsd_ack));

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy), .int1(blit_int1),
    .scan_req(1'b0), .scan_addr(18'd0), .scan_data(), .scan_ack(),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr),
    .vsd_dout(vsd_dout), .vsd_ack(vsd_ack));

  // Dump at the FRAMEN-th frame boundary (counted from reset) — frame COUNT is memory-speed
  // independent, so this matches the default baseline's Nth frame exactly (unlike a cycle-
  // based BASE, which lands on different frames when SDRAM slows the CPU).
  // Drawing is an ASYNC blit queue pumped by the INT1 ISR (DMA-done chains the next blit),
  // so pc==0xFFE0A480 is where blits are QUEUED, not drained -- VRAM keeps filling after.
  // Sample when the queue is DRAINED: reach frame FRAMEN, then wait for the blitter to be
  // idle DRAIN_WIN cycles. Frame count + drained = a complete, timing-invariant frame that
  // must byte-match the baseline (frame count is memory-speed independent).
  int cyc=0, fcnt=0, idlecnt=0, FRAMEN=25, DRAIN_WIN=6000;
  initial begin void'($value$plusargs("FRAMEN=%d", FRAMEN)); void'($value$plusargs("DRAIN_WIN=%d", DRAIN_WIN)); end
  logic dumped=0; core_state_t sp;
  always @(posedge clk) if(!rst) begin
    sp<=state_w;
    if (pc_w==32'hFFE0A480 && state_w==CORE_FETCH && sp!=CORE_FETCH) fcnt<=fcnt+1;
    idlecnt <= blit_busy ? 0 : (idlecnt + 1);
    if (!dumped && fcnt>=FRAMEN && idlecnt>=DRAIN_WIN) begin
      dumped<=1;
      $writememh("build/vram_dump_sdram.hex", u_vram.mem);
      $writememh("build/pal_dump_sdram.hex",  u_sys.u_mem.pal);
      begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_vram.mem[i]!==16'h0) nz++;
        $display("SDRAM FRAME DUMP: frame=%0d cyc=%0d drained VRAM_nonzero=%0d -> vram_dump_sdram.hex", fcnt, cyc, nz); end
      $finish;
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !dumped) @(posedge clk);
    if (!dumped) begin
      $writememh("build/vram_dump_sdram.hex", u_vram.mem);
      $display("SDRAM FRAME DUMP (fallback): cyc=%0d pc=%08x", cyc, pc_w);
    end
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #800000000; $display("TIMEOUT"); $finish; end
endmodule

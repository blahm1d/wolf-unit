// tb_yunit_frame_fc.sv — default (BRAM) VRAM frame test, dumping at the FRAMEN-th frame
// boundary (same frame-count logic as tb_yunit_frame_sdram) so the two are compared at the
// SAME logical frame -> the diff isolates the VRAM-in-SDRAM change from attract animation.
`timescale 1ns/1ps
module tb_yunit_frame_fc;
  import tms34010_pkg::*;
  int MAX_CYCLES = 8000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00;
  end
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy), .int1(blit_int1));
  // Same drained-frame sampling as tb_yunit_frame_sdram (blit queue is async — sample when
  // the blitter is idle for DRAIN_WIN cycles after frame FRAMEN = a complete frame).
  int cyc=0, fcnt=0, idlecnt=0, FRAMEN=25, DRAIN_WIN=6000;
  initial begin void'($value$plusargs("FRAMEN=%d", FRAMEN)); void'($value$plusargs("DRAIN_WIN=%d", DRAIN_WIN)); end
  logic dumped=0; core_state_t sp;
  always @(posedge clk) if(!rst) begin
    sp<=state_w;
    if (pc_w==32'hFFE0A480 && state_w==CORE_FETCH && sp!=CORE_FETCH) fcnt<=fcnt+1;
    idlecnt <= blit_busy ? 0 : (idlecnt + 1);
    if (!dumped && fcnt>=FRAMEN && idlecnt>=DRAIN_WIN) begin
      dumped<=1;
      $writememh("build/vram_dump_fc.hex", u_sys.u_mem.vram);
      $writememh("build/pal_dump_fc.hex",  u_sys.u_mem.pal);
      begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_sys.u_mem.vram[i]!==16'h0) nz++;
        $display("FC FRAME DUMP: frame=%0d cyc=%0d drained VRAM_nonzero=%0d -> vram_dump_fc.hex", fcnt, cyc, nz); end
      $finish;
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !dumped) @(posedge clk);
    if (!dumped) $display("FC FRAME DUMP: never reached frame %0d (cyc=%0d)", FRAMEN, cyc);
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

// tb_yunit_frame.sv — run the fast-forwarded boot until the attract draw loop
// completes (it then sits in a delay loop), then dump VRAM + palette so an
// offline renderer can produce the first frame (pen_map6 -> palette -> RGB).
`timescale 1ns/1ps
module tb_yunit_frame;
  import tms34010_pkg::*;
  int MAX_CYCLES = 5500000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  // real unpacked gfx ROM (1 byte/pixel) feeding the blit source (make_gfx_hex.py)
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
  int cyc=0;
  // Sync to a completed frame: after a base cycle (many frames drawn by the
  // interrupt-driven main loop), wait until the per-frame render has just
  // returned (PC at the main loop's post-render flag-clear, ffe0a480) so VRAM
  // holds a full frame, then dump.
  localparam int BASE = 4500000;
  logic dumped=0; core_state_t sp;
  always @(posedge clk) if(!rst) begin
    sp<=state_w;
    if (!dumped && cyc>BASE && pc_w==32'hFFE0A480 && state_w==CORE_FETCH && sp!=CORE_FETCH) begin
      dumped<=1;
      $writememh("build/vram_dump.hex", u_sys.u_mem.vram);
      $writememh("build/pal_dump.hex",  u_sys.u_mem.pal);
      begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_sys.u_mem.vram[i]!==16'h0) nz++;
        $display("FRAME DUMP: cyc=%0d pc=%08x VRAM_nonzero=%0d -> build/vram_dump.hex + pal_dump.hex", cyc, pc_w, nz); end
      $finish;
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !dumped) @(posedge clk);
    if (!dumped) begin
      $writememh("build/vram_dump.hex", u_sys.u_mem.vram);
      $writememh("build/pal_dump.hex",  u_sys.u_mem.pal);
      $display("FRAME DUMP (fallback, no frame-boundary): cyc=%0d pc=%08x", cyc, pc_w);
    end
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

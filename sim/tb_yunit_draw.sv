// tb_yunit_draw.sv — why is the screen static? Measure, per frame window:
//   - blitter activity: DMA-region register writes + GO (COMMAND bit15) writes
//   - the DI-handler gate flags @10DE3D8 / @10DE3B8 (mainram)
//   - how deep the per-frame render ffeaefc0 gets (first PCs inside it)
//   - CPU writes to VRAM (region 0x000xxxxx) outside the blitter
`timescale 1ns/1ps
module tb_yunit_draw;
  import tms34010_pkg::*;
  int MAX_CYCLES = 12000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00; end
  logic [15:0] in0=16'hFFFF, in1=16'hFFFF, in2=16'hFFFF, dsw=16'hFFFF;
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}), .blit_busy(blit_busy), .int1(blit_int1));

  int cyc=0;
  int n_dmaw=0, n_go=0, n_vramw=0, n_rend=0;
  // gate flags: @10DE3D8 -> ram[0xDE3D], @10DE3B8 -> ram[0xDE3B]
  wire [15:0] g3d8 = u_sys.u_mem.ram[16'hDE3D];
  wire [15:0] g3b8 = u_sys.u_mem.ram[16'hDE3B];
  logic [15:0] g3d8p=16'hDEAD, g3b8p=16'hDEAD;
  wire acc = mem_req && mem_ack;
  // trace the first 24 distinct PCs inside ffeaefc0's neighborhood after each render entry
  core_state_t sf; int rend_trace=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    sf<=state_w;
    if (acc && mem_we && mem_addr[31:20]==12'h01a) begin
      n_dmaw<=n_dmaw+1;
      if (mem_addr[7:4]==4'h8 && mem_wdata[15]) begin n_go<=n_go+1;
        if (n_go<5) $display("[GO cyc=%0d] DMA GO cmd=%04x pc=%08x", cyc, mem_wdata[15:0], pc_w); end
    end
    if (acc && mem_we && mem_addr[31:21]==11'h000) n_vramw<=n_vramw+1; // CPU VRAM write
    // render entry + shallow trace of its first instructions (once)
    if (pc_w==32'hFFEAEFC0 && state_w==CORE_FETCH && sf!=CORE_FETCH) begin
      n_rend<=n_rend+1;
      if (n_rend==200) rend_trace<=40;  // trace a mid-run render call
    end
    if (rend_trace>0 && state_w==CORE_FETCH && sf!=CORE_FETCH) begin
      $display("[REND pc=%08x instr=%04x]", pc_w, instr_w);
      rend_trace<=rend_trace-1;
    end
    if (g3d8!==g3d8p) begin $display("[G3D8 cyc=%0d] @10DE3D8: %04x -> %04x (pc=%08x)",cyc,g3d8p,g3d8,pc_w); g3d8p<=g3d8; end
    if (g3b8!==g3b8p) begin $display("[G3B8 cyc=%0d] @10DE3B8: %04x -> %04x (pc=%08x)",cyc,g3b8p,g3b8,pc_w); g3b8p<=g3b8; end
    if (cyc%3000000==2999999)
      $display("[SAMPLE cyc=%0d] dma_writes=%0d GOs=%0d cpu_vram_writes=%0d renders=%0d", cyc, n_dmaw, n_go, n_vramw, n_rend);
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== SUMMARY: dma_writes=%0d GOs=%0d cpu_vram_writes=%0d renders=%0d g3d8=%04x g3b8=%04x pc=%08x",
             n_dmaw, n_go, n_vramw, n_rend, g3d8, g3b8, pc_w);
    $finish;
  end
  initial begin #(64'd6000000000); $display("HARD TIMEOUT"); $finish; end
endmodule

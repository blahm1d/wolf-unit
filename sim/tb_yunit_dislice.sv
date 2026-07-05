// tb_yunit_dislice.sv — do BOTH display-interrupt slices fire?
// Slice A = scanline 0x9A branch (ffe0e0d0 side: sets frame flag, re-arms 0x11A)
// Slice B = scanline 0x11A branch (ffe0e310 side: per-frame work, re-arms 0x9A)
// Count entries to each branch + sample DPYINT reg + record ISR-read values.
`timescale 1ns/1ps
module tb_yunit_dislice;
  import tms34010_pkg::*;
  int MAX_CYCLES = 9000000;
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
  int cyc=0; core_state_t sf;
  int n_isr=0, n_sliceA=0, n_sliceB=0, n_dpyint_rd=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    sf<=state_w;
    if (state_w==CORE_FETCH && sf!=CORE_FETCH) begin
      if (pc_w==32'hFFE0DEF0) n_isr<=n_isr+1;       // ISR entry
      if (pc_w==32'hFFE0E0D0) n_sliceA<=n_sliceA+1;  // ==0x9A branch taken
      if (pc_w==32'hFFE0E310) n_sliceB<=n_sliceB+1;  // !=0x9A branch (0x11A slice)
    end
    // ISR read of DPYINT @C00000A0: log the first few values returned
    if (mem_req && mem_ack && !mem_we && mem_addr==32'hC00000A0 && n_dpyint_rd<8) begin
      n_dpyint_rd<=n_dpyint_rd+1;
      $display("[DPYINT-RD cyc=%0d] returns %04x (pc=%08x)", cyc, mem_rdata[15:0], pc_w);
    end
    if (cyc%3000000==2999999) begin
      $display("[SAMPLE cyc=%0d] ISR=%0d sliceA(9A)=%0d sliceB(11A)=%0d  DPYINT_reg=%04x  vcount=%0d",
        cyc, n_isr, n_sliceA, n_sliceB, u_core.u_io_regs.io_reg[5'h0A],
        u_core.u_io_regs.u_video.vcount);
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== SUMMARY: ISR_entries=%0d sliceA(9A)=%0d sliceB(11A)=%0d (frames ~%0d) DPYINT=%04x",
      n_isr, n_sliceA, n_sliceB, (MAX_CYCLES-2300000)/72576, u_core.u_io_regs.io_reg[5'h0A]);
    $finish;
  end
  initial begin #(64'd4000000000); $display("HARD TIMEOUT"); $finish; end
endmodule

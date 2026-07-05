// tb_yunit_pblt2.sv — trace how A0 gets its garbage X in the line-draw setup.
// MAME: fff4dbb0 MOVI FFF50620h,A9; fff4dbe0 MOVE *A9+,A2,0 (16b -> A2=0202);
//       fff4dc00 MOVE *A9+,A0,1 (32b -> A0=000F0005); fff4dc10 MOVE *A9+,A1,1 (32b).
// Ours: A0=000FFDBC (X garbage), A1=000F0186 (correct). Find the divergence.
// Uses the fast-forward ROM. Questa only.

`timescale 1ns/1ps
module tb_yunit_pblt2;
  import tms34010_pkg::*;
  int MAX_CYCLES = 6000000;

  logic clk=0, rst=1; always #5 clk=~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;
  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;

  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w)
  );
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .blit_busy(blit_busy)
  );

  int cyc=0;
  wire [31:0] A0 = u_core.u_regfile.a_regs[0];
  wire [31:0] A1 = u_core.u_regfile.a_regs[1];
  wire [31:0] A2 = u_core.u_regfile.a_regs[2];
  wire [31:0] A9 = u_core.u_regfile.a_regs[9];
  wire [4:0]  FS0 = u_core.st_value[4:0];
  wire [4:0]  FS1 = u_core.st_value[10:6];

  logic reached=0, draw=0; int blits=0, pixblts=0, drawobj=0; logic busy_d=0;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    busy_d <= blit_busy; if (blit_busy && !busy_d) blits <= blits+1;
    if (cyc % 1000000 == 0 && cyc>0) $display("hb cyc=%0d pc=%08x state=%0d mem_req=%b mem_ack=%b mem_we=%b mem_addr=%08x pixblts=%0d", cyc, pc_w, state_w, mem_req, mem_ack, mem_we, mem_addr, pixblts);
    if (state_w==CORE_FETCH && mem_req && mem_ack) begin
      if (mem_addr[31:8]==24'hfff4fc && !draw) begin draw<=1; $display("reached DRAW loop fff4fcxx @ cyc %0d", cyc); end
      if (mem_addr==32'hfff4fe50) begin pixblts<=pixblts+1;
        if (pixblts<3) $display("PIXBLT @cyc%0d B0/SADDR=%08x B1/SPTCH=%08x B2/DADDR=%08x B3/DPTCH=%08x B7/DYDX=%08x B8=%08x B9=%08x PSIZE=%0d",
          cyc, u_core.u_regfile.b_regs[0], u_core.u_regfile.b_regs[1], u_core.u_regfile.b_regs[2], u_core.u_regfile.b_regs[3],
          u_core.u_regfile.b_regs[7], u_core.u_regfile.b_regs[8], u_core.u_regfile.b_regs[9], u_core.io_psize); end
      if (mem_addr==32'hfff4fc40) drawobj<=drawobj+1;
      if (mem_addr[31:16]==16'hffe0 && cyc>50000 && !reached) begin reached<=1; $display("reached MAIN ffe0xxxx @ %08x cyc %0d", mem_addr, cyc); end
    end
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES) @(posedge clk);
    begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_sys.u_mem.vram[i]!==16'h0) nz++;
      $display("DONE cyc=%0d final_pc=%08x draw=%b main=%b blits=%0d VRAM_nonzero=%0d", cyc, pc_w, draw, reached, blits, nz); end
    $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

// tb_yunit_a0probe.sv — trace how A0 gets its garbage X in the line-draw setup.
// MAME: fff4dbb0 MOVI FFF50620h,A9; fff4dbe0 MOVE *A9+,A2,0 (16b -> A2=0202);
//       fff4dc00 MOVE *A9+,A0,1 (32b -> A0=000F0005); fff4dc10 MOVE *A9+,A1,1 (32b).
// Ours: A0=000FFDBC (X garbage), A1=000F0186 (correct). Find the divergence.
// Uses the fast-forward ROM. Questa only.

`timescale 1ns/1ps
module tb_yunit_a0probe;
  import tms34010_pkg::*;
  int MAX_CYCLES = 1500000;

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

  logic reached=0;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (cyc % 300000 == 0 && cyc>0) $display("hb cyc=%0d pc=%08x", cyc, pc_w);

    // step-sign computation (fff4f9a0-fa10): A2=+1; CVXYL A0->A3, A1->A4;
    // CMP A3,A4; JRP skip-NEG. MAME skips NEG (step stays +1); ours takes it (-1).
    if (state_w==CORE_FETCH && mem_req && mem_ack) begin
      if (pc_w==32'hfff4dc20) $display("SETUP done A0=%08x A1=%08x", A0, A1);
      if (pc_w==32'hfff4f9c0) $display("f9c0 CVXYL A3<-A0: A3(=A0)=%08x", u_core.u_regfile.a_regs[3]);
      if (pc_w==32'hfff4f9e0) $display("f9e0 CVXYL A4<-A1: A3(lin A0)=%08x A4(=A1)=%08x", u_core.u_regfile.a_regs[3], u_core.u_regfile.a_regs[4]);
      if (pc_w==32'hfff4f9f0) $display("f9f0 CMP A3,A4: A3(lin A0)=%08x A4(lin A1)=%08x", u_core.u_regfile.a_regs[3], u_core.u_regfile.a_regs[4]);
      if (pc_w==32'hfff4fa00) $display("fa00 JRP: ST=%08x (N=%b C=%b Z=%b V=%b) A2=%08x", u_core.st_value, u_core.st_value[31], u_core.st_value[30], u_core.st_value[29], u_core.st_value[28], A2);
      if (pc_w==32'hfff4fa10) $display("fa10 NEG A2 TAKEN (=> step -1; MAME skips this) A2=%08x", A2);
      if (pc_w==32'hfff4fa30) $display("fa30 reached (post JRP). A2=%08x", A2);
      if (pc_w==32'hfff4fa60) begin $display("fa60 DRAV: A0=%08x A1=%08x A2=%08x", A0, A1, A2); reached<=1; end
    end
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !reached) @(posedge clk);
    repeat (20) @(posedge clk);
    $display("DONE cyc=%0d reached_setup=%b", cyc, reached);
    $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

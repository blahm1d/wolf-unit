// tb_yunit_dydx0.sv — trace the DYDX (PIXBLT block-size) assembly to find where
// our sim loses the height. MAME: table=0x68; SLL 0x1C,A5 -> 0x80000000;
// SRL 0x1C,A5 -> 0x8; MOVY A6,A5 -> 0x00060008; RL 0x10,A5 -> 0x00080006.
// Ours ends with B7=0x00000006 (height 0). Uses fast-forward ROM. Questa only.
`timescale 1ns/1ps
module tb_yunit_dydx0;
  import tms34010_pkg::*;
  int MAX_CYCLES = 1200000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .blit_busy(blit_busy), .int1(blit_int1));
  int cyc=0; logic done=0;
  wire [31:0] A4=u_core.u_regfile.a_regs[4], A5=u_core.u_regfile.a_regs[5], A6=u_core.u_regfile.a_regs[6];
  int npass=0;
  logic [31:0] tblent=0;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (state_w==CORE_FETCH && mem_req && mem_ack) begin
      if (pc_w==32'hfff4fd20) tblent <= A5;               // A5 = table entry just read
      if (pc_w==32'hfff4fd90) begin
        npass <= npass + 1;
        if (u_core.u_regfile.b_regs[7]==32'h0)
          $display("PASS#%0d DYDX=0 !! table_entry(A5@fd20)=%08x  cyc=%0d", npass, tblent, cyc);
      end
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES) @(posedge clk);
    repeat (10) @(posedge clk);
    $display("DONE cyc=%0d passes=%0d", cyc, npass);
    $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

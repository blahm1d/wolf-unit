// tb_yunit_dydx.sv — trace the DYDX (PIXBLT block-size) assembly to find where
// our sim loses the height. MAME: table=0x68; SLL 0x1C,A5 -> 0x80000000;
// SRL 0x1C,A5 -> 0x8; MOVY A6,A5 -> 0x00060008; RL 0x10,A5 -> 0x00080006.
// Ours ends with B7=0x00000006 (height 0). Uses fast-forward ROM. Questa only.
`timescale 1ns/1ps
module tb_yunit_dydx;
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
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (state_w==CORE_FETCH && mem_req && mem_ack && !done) begin
      case (pc_w)
        32'hfff4fd10: $display("fd10 (MOVE *A4+,A5): A4=%08x A5=%08x", A4, A5);
        32'hfff4fd40: $display("fd40 (SLL 1Ch,A5):   A5=%08x  <- before SLL28", A5);
        32'hfff4fd50: $display("fd50 (SRL 1Ch,A5):   A5=%08x  <- after SLL28 (MAME 0x80000000)", A5);
        32'hfff4fd60: $display("fd60 (MOVY A6,A5):   A5=%08x A6=%08x <- after SRL28 (MAME A5=0x8)", A5, A6);
        32'hfff4fd70: $display("fd70 (RL 10h,A5):    A5=%08x  <- after MOVY (MAME 0x00060008)", A5);
        32'hfff4fd80: $display("fd80 (MOVE A5,B7):   A5=%08x  <- after RL (MAME 0x00080006)", A5);
        32'hfff4fd90: begin $display("fd90: B7/DYDX=%08x (MAME 0x00080006)", u_core.u_regfile.b_regs[7]); done<=1; end
      endcase
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !done) @(posedge clk);
    repeat (10) @(posedge clk);
    $display("DONE cyc=%0d", cyc);
    $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

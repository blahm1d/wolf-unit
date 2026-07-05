`timescale 1ns/1ps
module tb_yunit_saddr2;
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
    cyc<=cyc+1;
    if (state_w==CORE_FETCH && mem_req && mem_ack && !done) begin
      case (pc_w)
        32'hfff4fc40: $display("fc40 (MOVB *A0,A4=char):  A0=%08x", u_core.u_regfile.a_regs[0]);
        32'hfff4fc50: $display("fc50 (char):             A4=%08x  <- MAME 0x55", A4);
        32'hfff4fc80: $display("fc80 (SLL 3,A4):          A4=%08x  <- MAME 0x35 (char-0x20)", A4);
        32'hfff4fc90: $display("fc90 (ADDI FFF55010,A4):  A4=%08x  <- MAME 0x1A8", A4);
        32'hfff4fcc0: $display("fcc0 (MOVB *A4,A4):       A4=%08x  <- MAME FFF551B8 (addr before MOVB)", A4);
        32'hfff4fcd0: $display("fcd0 (SLL 5,A4):          A4=%08x  <- MAME 0x22 (glyphidx after MOVB)", A4);
        32'hfff4fce0: $display("fce0 (ADDI FFF54B10,A4): A4=%08x (=glyphidx<<5; MAME 0x440)", A4);
        32'hfff4fd10: $display("fd10 (MOVE *A4+,A5,0):   A4=%08x  <- BEFORE ++ (MAME FFF54F50); FS0=%0d", A4, u_core.st_value[4:0]);
        32'hfff4fd20: $display("fd20 (after *A4+):       A4=%08x A5=%08x  <- MAME A4=FFF54F60 A5=00000068", A4, A5);
        32'hfff4fdf0: $display("fdf0 (MOVE *A4,A6,0):    A4=%08x  <- MAME FFF54F60", A4);
        32'hfff4fe00: $display("fe00 (ADDI FFF551E8,A6): A6=%08x  <- MAME 0x000008D0 (glyph src offset)", A6);
        32'hfff4fe30: begin $display("fe30 SADDR: A6=%08x  <- MAME FFF55AB8", A6); done<=1; end
      endcase
    end
  end
  initial begin
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES && !done) @(posedge clk);
    repeat (5) @(posedge clk); $display("DONE"); $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

`timescale 1ns/1ps
module tb_yunit_pbits;
  import tms34010_pkg::*;
  int MAX_CYCLES=1200000;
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
  int cyc=0, ns=0; logic started=0;
  // CORE_PBLT=13. capture the binary source reads (substep 0) of the FIRST PIXBLT.
  always @(posedge clk) if (!rst) begin
    cyc<=cyc+1;
    if (state_w==CORE_FETCH && mem_req && mem_ack && pc_w==32'hfff4fe50 && !started && cyc>1000000) started<=1;
    if (started && u_core.state_q==CORE_PBLT && u_core.pblt_substep_q==2'd0
        && mem_req && mem_ack && !mem_we && ns<48) begin
      $display("SRC x=%0d y=%0d addr=%08x size=%0d bit=%b", u_core.pblt_x_q, u_core.pblt_y_q,
               mem_addr, mem_size, mem_rdata[0]);
      ns<=ns+1;
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d",MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES && ns<48) @(posedge clk);
    repeat (5) @(posedge clk); $display("DONE ns=%0d",ns); $finish;
  end
  initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule

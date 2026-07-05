// tb_yunit_intstate.sv — THROWAWAY PROBE. After P0013 (don't abort an in-flight
// fetch for an interrupt), confirm the main loop runs interrupt-driven with NO
// derail: count interrupts / frame-advances / render calls, sample PC, catch derail.
`timescale 1ns/1ps
module tb_yunit_intstate;
  import tms34010_pkg::*;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;

  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00; end

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .blit_busy(blit_busy), .int1(blit_int1));

  int cyc=0; core_state_t sp;
  int n_int=0, n_adv=0, n_render=0; logic derailed=0;
  int nextsample=2300000;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    if (state_w==CORE_INT_PUSH_PC && sp!=CORE_INT_PUSH_PC) n_int<=n_int+1;
    sp<=state_w;
    if (pc_w==32'hFFE0A350 && state_w==CORE_FETCH) n_adv<=n_adv+1;
    if (pc_w==32'hFFEAEFC0 && state_w==CORE_FETCH) n_render<=n_render+1;
    if (cyc>=nextsample) begin
      $display("[cyc=%0d] pc=%08x ints=%0d adv=%0d rend=%0d", cyc, pc_w, n_int, n_adv, n_render);
      nextsample<=nextsample+500000;
    end
    if (!derailed && cyc>2300000 && pc_w<32'hFF000000 && pc_w>32'h00008000) begin
      derailed<=1; $display("== DERAIL to %08x @cyc=%0d (ints=%0d adv=%0d rend=%0d)",
        pc_w, cyc, n_int, n_adv, n_render);
    end
  end
  initial begin
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < 6000000 && !derailed) @(posedge clk);
    $display("== SUMMARY: interrupts=%0d frame-advances=%0d render-calls=%0d derailed=%0b final_pc=%08x",
      n_int, n_adv, n_render, derailed, pc_w);
    $finish;
  end
  initial begin #2500000000; $display("HARD TIMEOUT"); $finish; end
endmodule

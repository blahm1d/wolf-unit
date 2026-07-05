// tb_yunit_coin.sv — Phase 4 coin-up investigation. Long run: does the game ever
// poll IN1 (coins)? Is CMOS initialized? What attract state is it in? Insert a
// coin and watch for a credit/sound/CMOS response.
`timescale 1ns/1ps
module tb_yunit_coin;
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
  logic [15:0] in0=16'hFFFF, in1=16'hFFFF, in2=16'hFFFF, dsw=16'hFFFF;
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}), .blit_busy(blit_busy), .int1(blit_int1));
  int cyc=0; logic coined=0, saw_in1=0, saw_coinroutine=0;
  int n_in0=0, n_in1=0, n_dsw=0, n_cmos_w=0, n_snd=0;
  wire acc=mem_req&&mem_ack;
  wire is_in=(mem_addr[31:20]==12'h01c)&&(mem_addr[7:4]<4'd6);
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    if (acc && !mem_we && is_in) begin
      case (mem_addr[7:4]) 4'd0:n_in0<=n_in0+1; 4'd1:begin n_in1<=n_in1+1;
          if(!saw_in1) begin saw_in1<=1; $display("[cyc=%0d] FIRST IN1 read pc=%08x rdata=%04x",cyc,pc_w,mem_rdata[15:0]); end end
        4'd3:n_dsw<=n_dsw+1; default:; endcase
    end
    if (acc && mem_we && mem_addr[31:20]==12'h014) n_cmos_w<=n_cmos_w+1;
    if (acc && mem_we && mem_addr[31:20]==12'h01e) begin n_snd<=n_snd+1;
      if(coined) $display("[cyc=%0d] SOUND latch %04x pc=%08x (post-coin)",cyc,mem_wdata[15:0],pc_w); end
    if (pc_w==32'hFFEAFCB0 && !saw_coinroutine) begin saw_coinroutine<=1; $display("[cyc=%0d] reached coin routine ffeafcb0",cyc); end
    if (cyc==8000000) begin in1[0]<=1'b0; coined<=1; $display("[cyc=%0d] >>> COIN (IN1 bit0 low)",cyc); end
    if (cyc==8300000) in1[0]<=1'b1;
    // periodic state sample
    if (cyc%2000000==1500000) $display("[SAMPLE cyc=%0d] pc=%08x in0=%0d in1=%0d dsw=%0d cmos_w=%0d snd=%0d",
      cyc, pc_w, n_in0, n_in1, n_dsw, n_cmos_w, n_snd);
  end
  initial begin
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<11000000) @(posedge clk);
    $display("== SUMMARY: IN0=%0d IN1=%0d DSW=%0d CMOS_wr=%0d SND=%0d coin_routine_hit=%0b final_pc=%08x illegal=%0b",
      n_in0, n_in1, n_dsw, n_cmos_w, n_snd, saw_coinroutine, pc_w, illegal_w);
    // dump first 64 CMOS words (page 0) to see if initialized
    $write("CMOS[0..3f]:"); for (int i=0;i<64;i++) $write(" %04x", u_sys.u_mem.nvram[i]); $display("");
    $finish;
  end
  initial begin #(64'd6000000000); $display("HARD TIMEOUT"); $finish; end
endmodule

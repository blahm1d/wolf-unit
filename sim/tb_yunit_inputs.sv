// tb_yunit_inputs.sv — Phase 4 verification: inputs / CMOS / control-reg.
// Boots the interrupt-driven main loop, confirms the game polls the input
// region, then injects a COIN (IN1 bit0 low) and watches for the game's
// response: reads of IN1 with the coin low, and writes to CMOS / the sound
// latch (a coin sound + credit bookkeeping).
`timescale 1ns/1ps
module tb_yunit_inputs;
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

  // Inputs (active-low). DSW=0xFFFF -> USA1 coinage (bits0-5=0x3f) + test off.
  logic [15:0] in0=16'hFFFF, in1=16'hFFFF, in2=16'hFFFF, dsw=16'hFFFF;

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}), .blit_busy(blit_busy), .int1(blit_int1));

  int cyc=0;
  int n_in_rd=0, n_in1_rd=0, n_cmos_wr_pre=0, n_cmos_wr_post=0, n_snd_pre=0, n_snd_post=0;
  logic coined=0, ill_caught=0;
  // recent distinct fetched PCs, for the first-illegal dump
  logic [31:0] ring[0:23]; logic [15:0] ringi[0:23]; int rp=0; core_state_t sf;
  always @(posedge clk) if(!rst) begin
    if (state_w==CORE_FETCH && sf!=CORE_FETCH) begin ring[rp]<=pc_w; ringi[rp]<=instr_w; rp<=(rp+1)%24; end
    sf<=state_w;
    if (illegal_w && !ill_caught) begin
      ill_caught<=1;
      $display("== FIRST ILLEGAL OPCODE @pc=%08x instr=%04x cyc=%0d (input_reads=%0d cmos_wr=%0d) ==",
               pc_w, instr_w, cyc, n_in_rd, n_cmos_wr_pre+n_cmos_wr_post);
      $display("   last 24 fetched PCs (oldest->newest):");
      for (int i=0;i<24;i++) begin automatic int k=(rp+i)%24;
        if (ring[k]!==32'h0) $display("     %08x  %04x", ring[k], ringi[k]); end
    end
  end
  wire acc      = mem_req && mem_ack;
  wire is_input = (mem_addr[31:20]==12'h01c) && (mem_addr[7:4] < 4'd6);
  wire is_in1   = (mem_addr[31:20]==12'h01c) && (mem_addr[7:4]==4'd1);
  wire is_cmos  = (mem_addr[31:20]==12'h014);
  wire is_snd   = (mem_addr[31:20]==12'h01e);
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    if (acc && !mem_we && is_input) n_in_rd<=n_in_rd+1;
    if (acc && !mem_we && is_in1) begin
      n_in1_rd<=n_in1_rd+1;
      if (coined && mem_rdata[0]==1'b0)
        $display("[cyc=%0d] game READ IN1 with COIN bit low (rdata=%04x) pc=%08x", cyc, mem_rdata[15:0], pc_w);
    end
    if (acc && mem_we && is_cmos) begin if(coined) n_cmos_wr_post<=n_cmos_wr_post+1; else n_cmos_wr_pre<=n_cmos_wr_pre+1; end
    if (acc && mem_we && is_snd)  begin
      if(coined) begin n_snd_post<=n_snd_post+1;
        $display("[cyc=%0d] SOUND latch write %04x pc=%08x (post-coin)", cyc, mem_wdata[15:0], pc_w);
      end else n_snd_pre<=n_snd_pre+1;
    end
    // insert a coin at 3.2M cyc (well into the main loop); hold ~200k cyc then release
    if (cyc==3200000) begin in1[0]<=1'b0; $display("[cyc=%0d] >>> COIN INSERTED (IN1 bit0 low)", cyc); coined<=1; end
    if (cyc==3400000) begin in1[0]<=1'b1; $display("[cyc=%0d] >>> coin released", cyc); end
    if (cyc==2000000) $display("[cyc=%0d] pre-coin: input reads so far=%0d (IN1=%0d), cmos writes=%0d, snd=%0d",
                               cyc, n_in_rd, n_in1_rd, n_cmos_wr_pre, n_snd_pre);
  end
  initial begin
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < 4500000) @(posedge clk);
    $display("== SUMMARY ==");
    $display("  input-region reads: %0d   (IN1 reads: %0d)", n_in_rd, n_in1_rd);
    $display("  CMOS writes: pre-coin=%0d  post-coin=%0d", n_cmos_wr_pre, n_cmos_wr_post);
    $display("  SOUND latch writes: pre-coin=%0d  post-coin=%0d", n_snd_pre, n_snd_post);
    $display("  final pc=%08x illegal=%0b", pc_w, illegal_w);
    $finish;
  end
  initial begin #2500000000; $display("HARD TIMEOUT"); $finish; end
endmodule

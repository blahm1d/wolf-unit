// tb_yunit_state.sv — Phase 4: track the game-state selector @10865A0 through
// boot->attract, catch the 200-frame gate (CMPI C8h @ffe0e990), log ANY bus-level
// IN1 read (catches register-indirect), insert a coin late, watch for a credit
// response (IN1 reads + CMOS/mainram writes + sound latch). Also traps the first
// illegal opcode (coverage lens was inconclusive - a missing instr may lurk).
`timescale 1ns/1ps
module tb_yunit_state;
  import tms34010_pkg::*;
  int MAX_CYCLES = 32000000;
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

  int cyc=0; logic coined=0, ill_caught=0, in1_seen=0;
  int n_in1=0, n_snd_post=0;
  wire acc = mem_req && mem_ack;
  wire is_in1 = (mem_addr[31:8]==24'h01C000) && (mem_addr[7:4]==4'd1);
  // game-state selector @0x10865A0 -> mainram word index (0x10865A0>>4)-0x100000 = 0x865A
  wire [15:0] gstate = u_sys.u_mem.ram[16'h865A];
  logic [15:0] gstate_p=16'hDEAD;
  // frame flag @1086760 -> ram[0x8676]; frame counter @10853D0 -> ram[0x853D]
  wire [15:0] fflag = u_sys.u_mem.ram[16'h8676];
  wire [15:0] fcnt  = u_sys.u_mem.ram[16'h853D];
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    // game-state changes (value + when)
    if (gstate !== gstate_p) begin
      $display("[STATE cyc=%0d] @10865A0: %04x -> %04x  (pc=%08x fflag=%04x fcnt=%04x)",
               cyc, gstate_p, gstate, pc_w, fflag, fcnt);
      gstate_p <= gstate;
    end
    // ANY bus read of IN1 (catches register-indirect)
    if (acc && !mem_we && is_in1) begin
      n_in1<=n_in1+1;
      if (!in1_seen || (coined && mem_rdata[0]==1'b0)) begin
        in1_seen<=1;
        $display("[IN1 cyc=%0d] read @%08x rdata=%04x pc=%08x%s", cyc, mem_addr, mem_rdata[15:0], pc_w,
                 (coined && mem_rdata[0]==1'b0) ? "  <<< COIN BIT SEEN LOW" : "");
      end
    end
    if (acc && mem_we && mem_addr[31:20]==12'h01e && coined) begin
      n_snd_post<=n_snd_post+1;
      $display("[SND cyc=%0d] latch %04x pc=%08x (post-coin)", cyc, mem_wdata[15:0], pc_w);
    end
    // post-coin CMOS writes = credit/audit bookkeeping (log address + value)
    if (acc && mem_we && mem_addr[31:20]==12'h014 && coined)
      $display("[CMOSW cyc=%0d] @%08x <= %08x pc=%08x (post-coin)", cyc, mem_addr, mem_wdata, pc_w);
    if (illegal_w && !ill_caught) begin
      ill_caught<=1;
      $display("== ILLEGAL OPCODE @pc=%08x instr=%04x cyc=%0d gstate=%04x ==", pc_w, instr_w, cyc, gstate);
    end
    // coin at 24M (~330 frames), hold 300k cyc (~4 frames)
    if (cyc==24000000) begin in1[0]<=1'b0; coined<=1; $display("[cyc=%0d] >>> COIN inserted", cyc); end
    if (cyc==24300000) in1[0]<=1'b1;
    // START1 (IN1 bit 2) at 26M, hold ~6 frames — game should start (gstate leaves 0x30)
    if (cyc==26000000) begin in1[2]<=1'b0; $display("[cyc=%0d] >>> START1 pressed", cyc); end
    if (cyc==26450000) in1[2]<=1'b1;
    // frame dumps: pre-coin title, post-coin (credits shown?), post-START (game?)
    if (cyc==23500000) begin
      $writememh("build/vram_precoin.hex", u_sys.u_mem.vram); $writememh("build/pal_precoin.hex", u_sys.u_mem.pal);
      $display("[cyc=%0d] frame dump: precoin", cyc); end
    if (cyc==25500000) begin
      $writememh("build/vram_postcoin.hex", u_sys.u_mem.vram); $writememh("build/pal_postcoin.hex", u_sys.u_mem.pal);
      $display("[cyc=%0d] frame dump: postcoin", cyc); end
    if (cyc==31000000) begin
      $writememh("build/vram_poststart.hex", u_sys.u_mem.vram); $writememh("build/pal_poststart.hex", u_sys.u_mem.pal);
      $display("[cyc=%0d] frame dump: poststart", cyc); end
    if (cyc%3000000==2999999)
      $display("[SAMPLE cyc=%0d] pc=%08x gstate=%04x fcnt=%04x in1_reads=%0d", cyc, pc_w, gstate, fcnt, n_in1);
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES && !ill_caught) @(posedge clk);
    $display("== SUMMARY: gstate=%04x fcnt=%04x IN1_reads=%0d snd_post_coin=%0d illegal=%0b final_pc=%08x",
             gstate, fcnt, n_in1, n_snd_post, illegal_w, pc_w);
    $finish;
  end
  initial begin #(64'd12000000000); $display("HARD TIMEOUT"); $finish; end
endmodule

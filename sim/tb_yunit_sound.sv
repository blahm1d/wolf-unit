// tb_yunit_sound.sv — Phase 5 END-TO-END: the full game (TMS34010 + yunit_memsys)
// driving the real Williams CVSD sound board through the sound latch. Boots via
// the ffwd ROM, inserts a coin at 24M cycles; the game writes the latch
// (0xFD50/0xFF50 = command 0x50) -> 6809 + YM2151/CVSD/DAC play the coin sound.
// Audio captured at 50 kHz (clk treated as 12 MHz) from 22M..29M cycles ->
// build/snd_e2e.csv. Gate: non-silent audio correlated with the coin.
`timescale 1ns/1ps
module tb_yunit_sound;
  int MAX_CYCLES = 29000000;
  logic clk=0, rst=1; always #41.666 clk=~clk;   // "12 MHz"
  logic mem_req, mem_we; logic [31:0] mem_addr;
  logic [5:0] mem_size; logic [31:0] mem_wdata, mem_rdata; logic mem_ack;
  import tms34010_pkg::*;
  core_state_t state_w; logic [31:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack;
  logic blit_busy, blit_int1;
  logic [7:0] snd_select; logic snd_trig, snd_reset;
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
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}),
    .int1(blit_int1), .snd_select(snd_select), .snd_trig(snd_trig), .snd_reset(snd_reset),
    .blit_busy(blit_busy));

  // The sound board: reset = system reset OR the game-controlled latch reset.
  logic [7:0]  pia_audio; logic [15:0] speech_out;
  logic signed [15:0] ym_l, ym_r; logic [31:0] snd_dbg;
  wire board_reset = rst | snd_reset;
  williams_cvsd_board u_board (
    .clock_12(clk), .reset(board_reset),
    .sound_select(snd_select), .sound_trig(snd_trig),
    .pia_audio(pia_audio), .speech_out(speech_out),
    .ym2151_left(ym_l), .ym2151_right(ym_r),
    .dbg_out(snd_dbg)
  );

  int cyc=0; logic coined=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  // log latch activity + board reset transitions
  logic snd_reset_p=1'b1; logic [7:0] sel_p=8'h0; logic trig_p=1'b0;
  always @(posedge clk) if(!rst) begin
    if (snd_reset!==snd_reset_p) $display("[SNDRST cyc=%0d] %0b -> %0b", cyc, snd_reset_p, snd_reset);
    if (snd_select!==sel_p || snd_trig!==trig_p)
      $display("[LATCH cyc=%0d] select=%02x trig=%0b", cyc, snd_select, snd_trig);
    snd_reset_p<=snd_reset; sel_p<=snd_select; trig_p<=snd_trig;
    if (cyc==24000000) begin in1[0]<=1'b0; coined<=1; $display("[cyc=%0d] >>> COIN", cyc); end
    if (cyc==24300000) in1[0]<=1'b1;
    if (cyc%3000000==2999999) $display("[SAMPLE cyc=%0d] pc=%08x", cyc, pc_w);
  end
  // audio capture 22M..29M at 50 kHz (every 240 clk)
  int fd, deci=0, nsamp=0;
  initial fd=$fopen("build/snd_e2e.csv","w");
  always @(posedge clk) if(!rst && cyc>22000000) begin
    deci <= (deci==239)?0:deci+1;
    if (deci==0) begin
      $fwrite(fd,"%0d,%0d,%0d,%0d\n", ym_l, ym_r, $signed({1'b0,speech_out})-32768, $signed({8'h00,pia_audio})-128);
      nsamp<=nsamp+1;
    end
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== E2E DONE: %0d audio samples -> build/snd_e2e.csv (coin@24M)", nsamp);
    $fclose(fd); $finish;
  end
  initial begin #(64'd60000000000); $display("HARD TIMEOUT"); $fclose(fd); $finish; end
endmodule

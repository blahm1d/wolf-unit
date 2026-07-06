// tb_yunit_sound.sv — Phase 5 END-TO-END: the full game (TMS34010 + yunit_memsys)
// driving the real Williams CVSD sound board through the sound latch. Boots via
// the ffwd ROM, inserts a coin at 24M cycles; the game writes the latch
// (0xFD50/0xFF50 = command 0x50) -> 6809 + YM2151/CVSD/DAC play the coin sound.
// Audio captured at 50 kHz (clk treated as 12 MHz) from 22M..29M cycles ->
// build/snd_e2e.csv. Gate: non-silent audio correlated with the coin.
`timescale 1ns/1ps
module tb_yunit_sound;
  int MAX_CYCLES = 58000000;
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
  // MAME-faithful: the game's latch reset (bit8) halts only the 6809+bank;
  // the system power-on reset initializes the whole board once.
  wire board_reset = rst | snd_reset;   // (kept for the BRST log)
  williams_cvsd_board u_board (
    .clock_12(clk), .reset(snd_reset), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig),
    .pia_audio(pia_audio), .speech_out(speech_out),
    .ym2151_left(ym_l), .ym2151_right(ym_r),
    .dbg_out(snd_dbg),
    // sound ROMs come from hex here (non-SYNTHESIS); ioctl load port idle
    .snd_dl_clk(1'b0), .snd_dl_addr(18'd0), .snd_dl_data(8'd0), .snd_dl_we(1'b0)
  );

  int cyc=0; logic coined=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  // sound-board 6809 timeline: pc + a re-arm counter (YM 0x14=0x15 write) to see
  // boot delay loop -> self-test (ints masked) -> operational ($82DD) transitions.
  wire [15:0] snd_pc = u_board.main_cpu.pc;
  int snd_rearm=0; logic [15:0] ym_a_p=16'h0;
  always @(posedge clk) if(!rst) begin
    // count writes to YM data port 0x2001 (proxy for re-arm/heartbeat activity)
    if (snd_dbg[15:0]==16'h2001 && ym_a_p!=16'h2001) snd_rearm<=snd_rearm+1;
    ym_a_p<=snd_dbg[15:0];
    if (cyc%2000000==1999999)
      $display("[SNDPC cyc=%0d] snd_pc=%04x rearm=%0d", cyc, snd_pc, snd_rearm);
  end
  // 6809 diagnostics: trace the first fetches after the FINAL reset release,
  // and a region histogram after the coin (is the 6809 alive? does it touch
  // the PIA/CVSD/page after the command?).
  logic [15:0] a_p=16'h0; int n_alog=0; logic brst_p=1'b1;
  int h_rom=0,h_ram=0,h_pia=0,h_ym=0,h_cvsd=0,h_page=0,h_dist=0, hwin=0;
  always @(posedge clk) if(!rst) begin
    if (board_reset!==brst_p) begin
      $display("[BRST cyc=%0d] board_reset %0b -> %0b", cyc, brst_p, board_reset);
      if (board_reset==1'b0) n_alog<=0;   // re-arm the fetch trace on release
    end
    brst_p<=board_reset;
    if (!board_reset && snd_dbg[15:0]!==a_p) begin
      if (n_alog<10) begin
        $display("[6809 cyc=%0d addr=%04x di=%02x]", cyc, snd_dbg[15:0], snd_dbg[23:16]);
        n_alog<=n_alog+1;
      end
      h_dist<=h_dist+1;
      casez (snd_dbg[15:13])
        3'b000: h_ram<=h_ram+1;
        3'b001: h_ym<=h_ym+1;
        3'b010: h_pia<=h_pia+1;
        3'b011: begin if (snd_dbg[15:11]==5'b01111) h_page<=h_page+1; else h_cvsd<=h_cvsd+1; end
        default: h_rom<=h_rom+1;
      endcase
    end
    a_p<=snd_dbg[15:0];
    if (cyc>43900000) begin
      hwin<=hwin+1;
      if (hwin==120000) begin
        hwin<=0;
        $display("[SNDHIST cyc=%0d] dist=%0d rom=%0d ram=%0d pia=%0d ym=%0d cvsd=%0d page=%0d",
                 cyc, h_dist, h_rom, h_ram, h_pia, h_ym, h_cvsd, h_page);
        h_rom=0;h_ram=0;h_pia=0;h_ym=0;h_cvsd=0;h_page=0;h_dist=0;
      end
    end
  end
  // log latch activity + board reset transitions
  logic snd_reset_p=1'b1; logic [7:0] sel_p=8'h0; logic trig_p=1'b0;
  always @(posedge clk) if(!rst) begin
    if (snd_reset!==snd_reset_p) $display("[SNDRST cyc=%0d] %0b -> %0b", cyc, snd_reset_p, snd_reset);
    if (snd_select!==sel_p || snd_trig!==trig_p)
      $display("[LATCH cyc=%0d] select=%02x trig=%0b", cyc, snd_select, snd_trig);
    snd_reset_p<=snd_reset; sel_p<=snd_select; trig_p<=snd_trig;
    if (cyc==50000000) begin in1[0]<=1'b0; coined<=1; $display("[cyc=%0d] >>> COIN", cyc); end
    if (cyc==50300000) in1[0]<=1'b1;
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

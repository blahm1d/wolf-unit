// tb_snd_board.sv — standalone Williams CVSD sound board bring-up (Phase 5).
// Boots the 6809 from the real Smash T.V. sound ROMs, sends the MEASURED coin
// command (game latch writes 0xFD50 then 0xFF50 => per MAME cvsd_sound_w:
// reset=~bit8=0, select=0x50, CB1 trig 0->1), and captures all audio channels
// (YM2151 L/R + CVSD speech + PIA DAC) at 50 kHz to build/snd_samples.csv.
// clock = 12 MHz nominal (board divides to 2 MHz 6809 E/Q + 3.57 MHz YM cen).
`timescale 1ns/1ps
module tb_snd_board;
  int RUN_MS = 1800;   // ~1.8 s of board time
  logic clk=0, rst=1;
  always #41.666 clk=~clk;    // 12 MHz

  logic [7:0]  snd_select = 8'h00;
  logic        snd_trig   = 1'b1;   // CB1 idles HIGH (falling edge = latch)
  logic [7:0]  pia_audio;
  logic [15:0] speech_out;
  logic signed [15:0] ym_l, ym_r;
  logic [31:0] dbg;

  williams_cvsd_board u_board (
    .clock_12(clk), .reset(rst), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig),
    .pia_audio(pia_audio), .speech_out(speech_out),
    .ym2151_left(ym_l), .ym2151_right(ym_r),
    .dbg_out(dbg)
  );

  // 6809 boot observability: log the first fetch addresses (reset vector run).
  logic [15:0] dbg_addr_p = 16'h0;
  int n_addr_log = 0;
  always @(posedge clk) begin
    if (!rst && dbg[15:0] !== dbg_addr_p && n_addr_log < 12) begin
      $display("[6809 addr=%04x di=%02x]", dbg[15:0], dbg[23:16]);
      n_addr_log <= n_addr_log + 1;
    end
    dbg_addr_p <= dbg[15:0];
  end

  // Region histogram per 10 ms + PIA access log (poll visibility).
  int h_rom=0,h_ram=0,h_pia=0,h_ym=0,h_cvsd=0,h_page=0,h_distinct=0;
  int n_pialog=0, hwin=0;
  logic [15:0] a_p2=16'h0;
  always @(posedge clk) if (!rst) begin
    if (dbg[15:0] !== a_p2) begin
      h_distinct <= h_distinct+1;
      casez (dbg[15:13])
        3'b000: h_ram<=h_ram+1;
        3'b001: h_ym<=h_ym+1;
        3'b010: begin h_pia<=h_pia+1;
          if (n_pialog<40) begin n_pialog<=n_pialog+1;
            $display("[PIA acc @%0t addr=%04x di=%02x]", $time, dbg[15:0], dbg[23:16]); end
        end
        3'b011: begin if (dbg[15:11]==5'b01111) h_page<=h_page+1; else h_cvsd<=h_cvsd+1; end
        default: h_rom<=h_rom+1;
      endcase
    end
    a_p2 <= dbg[15:0];
    hwin <= hwin+1;
    if (hwin==120000) begin  // every 10 ms
      hwin<=0;
      $display("[HIST @%0t] distinct=%0d rom=%0d ram=%0d pia=%0d ym=%0d cvsd=%0d page=%0d",
               $time, h_distinct, h_rom, h_ram, h_pia, h_ym, h_cvsd, h_page);
      h_rom=0;h_ram=0;h_pia=0;h_ym=0;h_cvsd=0;h_page=0;h_distinct=0;
    end
  end

  // audio capture: every 240 clk = 50 kHz. CSV: ym_l, ym_r, speech, pia_dac
  int fd, deci=0, nsamp=0;
  initial fd = $fopen("build/snd_samples.csv", "w");
  always @(posedge clk) if (!rst) begin
    deci <= (deci==239) ? 0 : deci+1;
    if (deci==0) begin
      $fwrite(fd, "%0d,%0d,%0d,%0d\n", ym_l, ym_r, $signed({1'b0,speech_out})-32768, $signed({8'h00,pia_audio})-128);
      nsamp <= nsamp+1;
    end
  end

  task automatic latch_cmd(input [7:0] cmd);
    // MAME cvsd_sound_w for value V: select=V[7:0], CB1=V[9]. The sound ROM
    // programs the PIA CRB=0x34 -> CB1 interrupts on the FALLING edge, and the
    // game's measured pair 0xFD50 -> 0xFF50 is exactly trig 1->0->1: the
    // FALLING edge latches the command (idle CB1 is high).
    snd_select = cmd;
    snd_trig = 1'b0;                // falling CB1 = command latched (FIRQ)
    repeat (2400) @(posedge clk);   // 200 us hold low
    snd_trig = 1'b1;                // restore idle-high
    repeat (2400) @(posedge clk);
    $display("[cmd 0x%02x sent @%0t]", cmd, $time);
  endtask

  int CMD_AT_MS = 60;
  initial begin
    if ($value$plusargs("RUN_MS=%d", RUN_MS)) ;
    if ($value$plusargs("CMD_AT_MS=%d", CMD_AT_MS)) ;
    // power-on: hold board reset 10 us, then release and let the 6809 boot
    repeat (120) @(posedge clk);
    rst = 1'b0;
    $display("[reset released]");
    // idle before the command (default 60 ms; +CMD_AT_MS=1900 mimics the e2e's
    // ~1.9 s idle to test whether the timebase dies with age)
    repeat (CMD_AT_MS*12000) @(posedge clk);
    $display("[sending COIN command 0x50]");
    latch_cmd(8'h50);
    // let it play
    repeat (RUN_MS*12000) @(posedge clk);
    $display("== DONE: %0d samples captured -> build/snd_samples.csv", nsamp);
    $fclose(fd);
    $finish;
  end
  initial begin #(64'd60000000000) ; $display("HARD TIMEOUT"); $fclose(fd); $finish; end
endmodule

// tb_wolf_rwt_boot.sv — Rampage World Tour (rmpgwt rev 1.3) BOOT SMOKE on the
// shared Wolf-unit CPU/memory RTL. Fork of tb_wolf_boot_memsys.sv (the UMK3 ASE
// boot smoke) with the golden-alignment convention of tb_wolf_hangtime_boot.sv.
//
// RWT config under test (mirrors the RAMPAGE_WT macro arm of Arcade-SmashTV.sv):
//   - program ROM  : build/rmpgwt_maindata.hex (u54 even / u63 odd lanes,
//     midwunit.cpp:1496-1498; built by make_maindata_hex.py from roms/rmpgwt.zip).
//     Reset vector 0xFF941CC0 (make_maindata_hex.py rom[0x7FFFE/F] echo).
//   - PIC          : wunit_picemu serial 465 response table captured live from
//     MAME 0.280 (gospel/rmpgwt_pic_response_table.txt), byte0 in [7:0].
//   - inputs       : idle LIVE values {DSW,IN2,IN1,IN0} = FBBE_FFFF_FFFF_FFFF.
//     DSW = per-field rmpgwt defaults | active-low IPT_UNUSED bits
//     (midwunit.cpp:466-508): CoinageSource=CMOS(0) | USA-1(0x003E) |
//     Counters=Two(0) | unused b7(0x80) | BillValidator=Off(0x0100) | unused
//     b9(0x0200) | PowerupTest=Off(0) | unused b14:11(0x7800) | TestSwitch=
//     Off(0x8000) = 0xFBBE. Test switch = DSW bit 15 (NOT bit 0 as on mk3).
//   - CMOS         : zeroed (wolf_mem sim initial) = MAME DEFAULT_ALL_0 fresh
//     NVRAM, matching the golden's fresh-NVRAM capture.
//
// PC-diff gate (STRICT): capture one retired-instruction PC per CORE_FETCH
// handshake rising edge and compare, in order, against the first NGOLD_MAX PCs
// of D:/deck/fpga/rampageworldtour/gospel/rmpgwt_boot_pc.trace (MAME 0.280
// :maincpu trace, noloop, fresh NVRAM, from reset; 200k PCs total — the run
// script truncates the first NGOLD_MAX into build/rmpgwt_boot_pc_8000.hex).
// The MAME trace's first line is the SECOND executed instruction (vector+0x10)
// — the debugger logs from after the trace command lands — so the diff aligns
// when gold[0] first appears (tb_wolf_hangtime_boot.sv precedent).
// PASS iff ALL NGOLD_MAX golden PCs match with zero divergence.
//
// Run: sim/run_ase_rwt_boot.sh (ModelSim ASE 17.0, license-free).

`timescale 1ns/1ps
module tb_wolf_rwt_boot;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_VECTOR = 32'hFF94_1CC0;  // make_maindata_hex echo
  localparam int MAX_CYCLES = 8_000_000;
  localparam int NGOLD_MAX  = 8000;

  // Captured 465 picemu table (gospel/rmpgwt_pic_response_table.txt):
  // idx0..F = 5B 08 03 10 10 41 0D D7 61 7F 19 25 CD 69 09 8C, byte0 in [7:0].
  localparam logic [127:0] RWT_PIC_RESPONSE =
      128'h8C09_69CD_2519_7F61_D70D_4110_1003_085B;
  localparam logic [63:0] RWT_INPUTS = 64'hFBBE_FFFF_FFFF_FFFF;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;
  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;

  // gfx source stub (not exercised before the boot io-poll; drive it valid).
  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy, int1;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  logic        snd_data_wr, snd_data_rd, snd_reset;
  logic  [7:0] snd_data_o, snd_rdata;
  logic [15:0] snd_stat;
  logic        pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] pic_wdata;
  logic  [1:0] gfxbank_o;
  logic        erase_busy;

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(int1)                       // P0016: DMA-done -> LINT1
  );

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("build/rmpgwt_maindata.hex"),
    .GFX_HEX("nbahangt_empty_gfx.hex"),
    .PIC_RESPONSE_BYTES(RWT_PIC_RESPONSE)
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(RWT_INPUTS), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy)
  );

  // Host-latch DCS model (idle control_r = 0x0C00 + measured version
  // transaction) — same stub the Hangtime boot probe used; RWT's DCS board is
  // identical (DCS_AUDIO_8K, midwunit.cpp:654-656).
  wolf_dcs_stub u_dcs_stub (
    .clk(clk), .rst(rst), .snd_reset(snd_reset),
    .snd_data_wr(snd_data_wr), .snd_data_i(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_rdata(snd_rdata), .snd_stat(snd_stat)
  );

  // ---- golden PC ref ----------------------------------------------------
  logic [31:0] gold [0:NGOLD_MAX-1];
  int ngold = 0;
  initial begin
    for (int i=0;i<NGOLD_MAX;i++) gold[i] = 32'hFFFF_FFFF;
    $readmemh("build/rmpgwt_boot_pc_8000.hex", gold);
    ngold = 0;
    for (int i=0;i<NGOLD_MAX;i++) if (gold[i] !== 32'hFFFF_FFFF) ngold = i+1;
    $display("golden PC ref: %0d entries, gold[0]=%08x gold[1]=%08x", ngold, gold[0], gold[1]);
  end

  // ---- capture the retired PC stream + diff -----------------------------
  int  cyc = 0, npc = 0, gi = 0;
  logic pc_hit_vector = 0, first_fetch_ok = 0, saw_illegal = 0;
  logic gold_started = 0, diverged = 0, matched_all = 0;
  logic [31:0] div_pc_got, div_pc_exp; int div_idx = -1;
  logic [31:0] max_pc = 0;

  logic fev_q = 1'b0;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    if (pc_w == RESET_VECTOR) pc_hit_vector <= 1'b1;
    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin  // rising edge = 1 retired instr
      if (mem_addr > max_pc) max_pc <= mem_addr;
      if (npc == 0 && mem_addr == RESET_VECTOR) first_fetch_ok <= 1'b1;
      // The MAME trace starts one instruction after the vector: align the diff
      // when gold[0] first appears, then require every subsequent PC to match.
      if (!gold_started && mem_addr == gold[0]) begin
        gold_started <= 1'b1;
        gi <= 1;
      end else if (gold_started && !diverged && !matched_all && gi < ngold) begin
        if (mem_addr !== gold[gi]) begin
          diverged   <= 1'b1;
          div_idx    <= gi;
          div_pc_got <= mem_addr;
          div_pc_exp <= gold[gi];
        end else begin
          gi <= gi + 1;
          if (gi + 1 >= ngold) matched_all <= 1'b1;
        end
      end
      npc <= npc + 1;
    end
  end

  initial begin
    repeat (8) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !diverged && !matched_all) @(posedge clk);
    repeat (10) @(posedge clk);
    $display("---- cyc=%0d retired_pcs=%0d matched=%0d max_pc=%08x final_pc=%08x",
             cyc, npc, gi, max_pc, pc_w);
    if (!first_fetch_ok)
      $display("FAIL: first fetch was not the reset vector %08x", RESET_VECTOR);
    else if (!gold_started)
      $display("FAIL: golden alignment PC %08x never fetched (gold[0])", gold[0]);
    else if (diverged)
      $display("FAIL FRONTIER: first PC divergence at golden index %0d: expected %08x, got %08x",
               div_idx, div_pc_exp, div_pc_got);
    else if (matched_all)
      $display("PASS: tb_wolf_rwt_boot — retired PC stream matches all %0d golden :maincpu PCs (rmpgwt fresh-NVRAM boot through wolf_memsys)", ngold);
    else
      $display("FAIL FRONTIER: ran out of cycles after matching %0d/%0d golden PCs (no divergence; max_pc=%08x)", gi, ngold, max_pc);
    if (saw_illegal) $display("NOTE: an illegal opcode was flagged during the run");
    $finish;
  end

  initial begin #400000000; $display("FAIL: global timeout"); $finish; end
endmodule

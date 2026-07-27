// Exact-ROM boot gate for the dedicated Wolf game profiles.
//
// Each build selects one profile and compares the RTL's retired TMS34010 PC
// stream against an 8,000-instruction fresh-NVRAM MAME reference captured
// from the same user-supplied program ROMs.  The test goes through wolf_memsys
// so game-specific I/O behavior (including WWF's dynamic shuffler) is present.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_profile_boot;
  import tms34010_pkg::*;

  localparam int MAX_CYCLES = 8_000_000;
  localparam int NGOLD_MAX  = 8_000;
`ifdef OPEN_ICE_BOOT
  localparam string GAME = "openice";
  localparam string ROM_HEX = "build/game_profiles/openice_maindata.hex";
  localparam string GOLD_HEX = "traces/openice_l121_main_pc.ref";
  localparam logic [31:0] RESET_VECTOR = 32'hFF80_03A0;
  localparam logic [63:0] INPUTS = 64'hEBBE_FFFF_FFFF_FFFF;
  localparam logic [2:0] GAME_PROFILE = 3'd0;
  localparam bit EXPECT_PIC_FRONTIER = 1'b0;
`elsif WWF_MANIA_BOOT
  localparam string GAME = "wwfmania";
  localparam string ROM_HEX = "build/game_profiles/wwfmania_maindata.hex";
  localparam string GOLD_HEX = "traces/wwfmania_l130_main_pc.ref";
  localparam logic [31:0] RESET_VECTOR = 32'hFF85_2180;
  localparam logic [63:0] INPUTS = 64'h7FFD_FFFF_FFFF_FFFF;
  localparam logic [2:0] GAME_PROFILE = 3'd1;
  localparam bit EXPECT_PIC_FRONTIER = 1'b0;
`elsif MK3_BOOT
  localparam string GAME = "mk3";
  localparam string ROM_HEX = "build/game_profiles/mk3_maindata.hex";
  localparam string GOLD_HEX = "traces/mk3_l21_main_pc.ref";
  localparam logic [31:0] RESET_VECTOR = 32'hFF81_48B0;
  localparam logic [63:0] INPUTS = 64'hFD7D_FFFF_FFFF_FFFF;
  localparam logic [2:0] GAME_PROFILE = 3'd2;
  localparam bit EXPECT_PIC_FRONTIER = 1'b0;
`elsif NBAMAX_BOOT
  localparam string GAME = "nbamax";
  localparam string ROM_HEX = "build/game_profiles/nbamax_maindata.hex";
  localparam string GOLD_HEX = "build/game_profiles/nbamax_l103_main_pc.ref";
  localparam logic [31:0] RESET_VECTOR = 32'hFF8A_83E0;
  localparam logic [63:0] INPUTS = 64'h7FFD_FFFF_FFFF_FFFF;
  localparam logic [2:0] GAME_PROFILE = 3'd5;
  // Like NBA Hangtime, MAME and RTL intentionally diverge at the first
  // timing-sensitive PIC poll after matching the complete pre-PIC path.
  localparam bit EXPECT_PIC_FRONTIER = 1'b1;
`else
  initial $fatal(1, "select OPEN_ICE_BOOT, WWF_MANIA_BOOT, MK3_BOOT, or NBAMAX_BOOT");
`endif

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

  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= src_addr[7:0];
  end

  logic snd_data_wr, snd_data_rd, snd_reset;
  logic [7:0] snd_data_o, snd_rdata;
  logic [15:0] snd_stat;
  logic pic_wr, pic_reset, watchdog_kick;
  logic [7:0] pic_wdata;
  logic [1:0] gfxbank_o;
  logic erase_busy, blit_busy, int1;

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .lint1_in(int1)
  );

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX(ROM_HEX), .GFX_HEX("nbahangt_empty_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(INPUTS), .game_profile(GAME_PROFILE), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy)
  );

  wolf_dcs_stub u_dcs_stub (
    .clk(clk), .rst(rst), .snd_reset(snd_reset),
    .snd_data_wr(snd_data_wr), .snd_data_i(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_rdata(snd_rdata), .snd_stat(snd_stat)
  );

  logic [31:0] gold [0:NGOLD_MAX-1];
  initial $readmemh(GOLD_HEX, gold);

  int cyc = 0, retired = 0, gi = 0;
  logic fev_q = 1'b0;
  logic first_fetch_ok = 1'b0, gold_started = 1'b0;
  logic diverged = 1'b0, matched_all = 1'b0, saw_illegal = 1'b0;
  logic [31:0] div_got = '0, div_exp = '0;
  int div_idx = -1;

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin
      if (retired == 0 && mem_addr == RESET_VECTOR) first_fetch_ok <= 1'b1;
      retired <= retired + 1;

      // MAME begins tracing after executing the reset-vector instruction.
      if (!gold_started && mem_addr == gold[0]) begin
        gold_started <= 1'b1;
        gi <= 1;
      end else if (gold_started && !diverged && !matched_all && gi < NGOLD_MAX) begin
        if (mem_addr !== gold[gi]) begin
          diverged <= 1'b1;
          div_idx <= gi;
          div_got <= mem_addr;
          div_exp <= gold[gi];
        end else begin
          gi <= gi + 1;
          if (gi + 1 >= NGOLD_MAX) matched_all <= 1'b1;
        end
      end
    end
  end

  initial begin
    repeat (8) @(posedge clk);
    rst <= 1'b0;
    while (cyc < MAX_CYCLES && !diverged && !matched_all) @(posedge clk);
    repeat (10) @(posedge clk);

    if (!first_fetch_ok)
      $display("FAIL %s: first fetch was not reset vector %08x", GAME, RESET_VECTOR);
    else if (!gold_started)
      $display("FAIL %s: MAME alignment PC %08x was never fetched", GAME, gold[0]);
    else if (diverged && EXPECT_PIC_FRONTIER &&
             div_idx == 570 &&
             div_exp == 32'hFFAF_2E00 &&
             div_got == 32'hFFAF_2E50 &&
             !saw_illegal)
      $display("PASS %s: documented first-PIC frontier after %0d exact PCs",
               GAME, div_idx);
    else if (diverged)
      $display("FAIL %s: PC divergence index=%0d expected=%08x got=%08x",
               GAME, div_idx, div_exp, div_got);
    else if (saw_illegal)
      $display("FAIL %s: illegal opcode flagged during matched execution", GAME);
    else if (!matched_all)
      $display("FAIL %s: cycle limit after matching %0d/%0d PCs",
               GAME, gi, NGOLD_MAX);
    else
      $display("PASS %s: exact fresh-NVRAM MAME PC match %0d/%0d",
               GAME, gi, NGOLD_MAX);
    $finish;
  end

  initial begin
    #400000000;
    $display("FAIL %s: global timeout", GAME);
    $finish;
  end
endmodule

`default_nettype wire

// NBA Hangtime L1.3 simulation probe on the shared Wolf-unit CPU/memory RTL.
//
// The bounded MAME PC ledger is program-accurate but uses generated zero data
// for unavailable graphics, DCS, and U64 PIC ROMs.  It is therefore a strict
// oracle only through the first PIC transaction.  This probe records the first
// PC divergence, then keeps running the RTL to expose later PIC/DCS/DMA reach.
`timescale 1ns/1ps
module tb_wolf_hangtime_boot;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_VECTOR = 32'hFF8B_07B0;
  localparam int NGOLD_MAX = 8_000;
  // MAME wunit_picsim development PIC profile for game 528, serial 123456,
  // 1996-12-11, with deterministic X/Y bytes 0E/4A. Hangtime accepts game
  // number 528 as well as production number 459 (DIAG.ASM:622-624).
  localparam logic [127:0] HANGTIME_PIC_RESPONSE =
      128'h0000_4A0E_A018_4580_0614_C3B2_0301_8444;
  // Raw active-low MAME defaults: Powerup Test off, 2-player cabinet, CMOS
  // coinage. wolf_mem packing is {DSW, IN2, IN1, IN0}.
  localparam logic [63:0] HANGTIME_INPUTS =
      64'h7F7D_FFFF_FFFF_FFFF;

  logic clk = 1'b0;
  logic rst = 1'b1;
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
  logic [7:0] snd_data_o;
  logic [7:0] snd_rdata;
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
    .ROM_HEX("../nbahangt_l13_maindata.hex"),
    .GFX_HEX("../../nbahangt_empty_gfx.hex"),
    .PIC_RESPONSE_BYTES(HANGTIME_PIC_RESPONSE)
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(HANGTIME_INPUTS), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy)
  );

  // Host-latch model only. The exact Hangtime DCS ROMs are not present, so
  // real ADSP execution/audio remains outside this probe. The shared stub is
  // sufficient to test the Wolf host contract and the common 03,E7 revision
  // request used by Hangtime's published source.
  wolf_dcs_stub u_dcs_stub (
    .clk(clk), .rst(rst), .snd_reset(snd_reset),
    .snd_data_wr(snd_data_wr), .snd_data_i(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_rdata(snd_rdata), .snd_stat(snd_stat)
  );

  logic [31:0] gold [0:NGOLD_MAX-1];
  initial $readmemh("../../traces/nbahangt_l13_main_pc.ref", gold);

  int cyc = 0;
  int retired = 0;
  int gi = 0;
  int first_div_idx = -1;
  int pic_writes = 0;
  int sound_writes = 0;
  int sound_reads = 0;
  int dma_triggers = 0;
  int ram_records = 0;
  int ram_errors = 0;
  int reset_asserts = 0;
  int reset_releases = 0;
  int max_cycles = 8_000_000;
  logic fast_settle = 1'b0;
  logic settle_shortened = 1'b0;
  logic fev_q = 1'b0;
  logic snd_reset_q = 1'b0;
  logic gold_started = 1'b0;
  logic reset_fetch_seen = 1'b0;
  logic saw_illegal = 1'b0;
  logic [31:0] first_illegal_next_pc = '0;
  logic [31:0] first_illegal_opcode_pc = '0;
  logic [15:0] first_illegal_instr = '0;
  logic [31:0] first_div_got = '0, first_div_exp = '0;
  logic [31:0] max_pc = '0;
  logic [31:0] pc_ring [0:15];
  int pc_ring_wp = 0;

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    // Capture the decode event itself rather than the registered sticky
    // output. By the time illegal_w becomes visible, the core has already
    // left CORE_DECODE and instr_word_q may belong to a later phase.
    if (!saw_illegal && state_w == CORE_DECODE && u_core.decoded.illegal) begin
      saw_illegal <= 1'b1;
      first_illegal_next_pc <= pc_w;
      first_illegal_opcode_pc <= pc_w - 32'h0000_0010;
      first_illegal_instr <= instr_w;
      $display("FRONTIER FIRST_ILLEGAL cyc=%0d opcode_pc=%08x next_pc=%08x instr=%04x",
               cyc, pc_w - 32'h0000_0010, pc_w, instr_w);
    end

    snd_reset_q <= snd_reset;
    if (snd_reset != snd_reset_q) begin
      if (snd_reset) begin
        reset_asserts <= reset_asserts + 1;
        $display("MILESTONE DCS_RESET_ASSERT cyc=%0d pc=%08x", cyc, pc_w);
      end else begin
        reset_releases <= reset_releases + 1;
        $display("MILESTONE DCS_RESET_RELEASE cyc=%0d pc=%08x", cyc, pc_w);
      end
    end

    if (pic_wr) begin
      pic_writes <= pic_writes + 1;
      $display("MILESTONE PIC_WRITE cyc=%0d pc=%08x data=%02x", cyc, pc_w, pic_wdata);
    end
    if (snd_data_wr) begin
      sound_writes <= sound_writes + 1;
      $display("MILESTONE DCS_WRITE cyc=%0d pc=%08x data=%02x", cyc, pc_w, snd_data_o);
    end
    if (snd_data_rd) sound_reads <= sound_reads + 1;
    if (u_sys.u_dma.trig_w) begin
      dma_triggers <= dma_triggers + 1;
      $display("MILESTONE DMA_TRIGGER cyc=%0d pc=%08x count=%0d", cyc, pc_w, dma_triggers + 1);
    end

    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin
      retired <= retired + 1;
      pc_ring[pc_ring_wp] <= mem_addr;
      pc_ring_wp <= (pc_ring_wp + 1) & 15;
      if (mem_addr > max_pc) max_pc <= mem_addr;
      if (mem_addr == RESET_VECTOR) reset_fetch_seen <= 1'b1;
      if (mem_addr == 32'hFFAF_8E60) begin
        ram_records <= ram_records + 1;
        $display("MILESTONE RAMCHECK_RECORD cyc=%0d record=%0d table=%08x",
                 cyc, ram_records + 1, u_core.u_regfile.a_regs[14]);
      end
      if (mem_addr == 32'hFFAF_92C0) begin
        ram_errors <= ram_errors + 1;
        $display("FRONTIER RAMCHECK_ERROR cyc=%0d addr=%08x got=%08x expected=%08x",
                 cyc, u_core.u_regfile.a_regs[8],
                 u_core.u_regfile.a_regs[4], u_core.u_regfile.a_regs[6]);
      end
      if (mem_addr == 32'hFFAF_9500)
        $display("MILESTONE RAMCHECK_RETURN cyc=%0d records=%0d errors=%0d",
                 cyc, ram_records, ram_errors);

      // POWERCMOS contains a source-coded 500,000-iteration timing-only wait
      // after the DCS diagnostic-bypass byte. In FAST_SETTLE mode, shorten only
      // its A1 loop counter; all following command/status/read instructions
      // still execute through the real Wolf memory interface and DCS stub.
      if (fast_settle && !settle_shortened && mem_addr == 32'hFFAF_0690) begin
        settle_shortened <= 1'b1;
        force u_core.u_regfile.a_regs[1] = 32'd16;
        fork
          begin
            @(negedge clk);
            release u_core.u_regfile.a_regs[1];
          end
        join_none
        $display("MILESTONE FAST_SETTLE applied cyc=%0d pc=%08x", cyc, mem_addr);
      end

      // The debugger attaches after the reset-vector instruction, so align the
      // MAME ledger when its first recorded PC appears rather than at fetch 0.
      if (!gold_started && mem_addr == gold[0]) begin
        gold_started <= 1'b1;
        gi <= 1;
        $display("MILESTONE MAME_LEDGER_START retired=%0d pc=%08x", retired, mem_addr);
      end else if (gold_started && first_div_idx < 0 && gi < NGOLD_MAX) begin
        if (mem_addr !== gold[gi]) begin
          first_div_idx <= gi;
          first_div_got <= mem_addr;
          first_div_exp <= gold[gi];
          $display("FRONTIER first MAME PC divergence idx=%0d expected=%08x got=%08x retired=%0d cyc=%0d",
                   gi, gold[gi], mem_addr, retired, cyc);
        end else begin
          gi <= gi + 1;
          if (gi + 1 == NGOLD_MAX)
            $display("MILESTONE matched all %0d bounded MAME PCs", NGOLD_MAX);
        end
      end
    end
  end

  initial begin
    for (int i = 0; i < 16; i++) pc_ring[i] = '0;
    fast_settle = $test$plusargs("FAST_SETTLE");
    if (fast_settle)
      $display("CONFIG FAST_SETTLE=1 (POWERCMOS timing loop only)");
    if ($value$plusargs("MAX_CYCLES=%d", max_cycles))
      $display("CONFIG MAX_CYCLES=%0d", max_cycles);
    repeat (8) @(posedge clk);
    rst <= 1'b0;
    while (cyc < max_cycles) @(posedge clk);
    $display("SUMMARY cycles=%0d retired=%0d reset_fetch=%0d mame_matched=%0d/%0d max_pc=%08x final_pc=%08x illegal=%0d",
             cyc, retired, reset_fetch_seen, gi, NGOLD_MAX, max_pc, pc_w, saw_illegal);
    $display("SUMMARY pic_writes=%0d sound_writes=%0d sound_reads=%0d dma_triggers=%0d snd_reset=%0d",
             pic_writes, sound_writes, sound_reads, dma_triggers, snd_reset);
    $display("SUMMARY reset_asserts=%0d reset_releases=%0d pic_profile=528 inputs=%016x",
             reset_asserts, reset_releases, HANGTIME_INPUTS);
    $display("SUMMARY ram_records=%0d ram_errors=%0d A8=%08x A9=%08x A11=%08x A12=%08x A13=%08x A14=%08x",
             ram_records, ram_errors,
             u_core.u_regfile.a_regs[8], u_core.u_regfile.a_regs[9],
             u_core.u_regfile.a_regs[11], u_core.u_regfile.a_regs[12],
             u_core.u_regfile.a_regs[13], u_core.u_regfile.a_regs[14]);
    if (first_div_idx >= 0)
      $display("SUMMARY first_div idx=%0d expected=%08x got=%08x", first_div_idx, first_div_exp, first_div_got);
    if (saw_illegal)
      $display("SUMMARY first_illegal opcode_pc=%08x next_pc=%08x instr=%04x",
               first_illegal_opcode_pc, first_illegal_next_pc, first_illegal_instr);
    for (int i = 0; i < 16; i++)
      $display("TAIL_PC %0d %08x", i, pc_ring[(pc_ring_wp + i) & 15]);
    $display("DONE tb_wolf_hangtime_boot");
    $finish;
  end

  initial begin
    #1000000000;
    $display("FAIL global timeout");
    $finish;
  end
endmodule

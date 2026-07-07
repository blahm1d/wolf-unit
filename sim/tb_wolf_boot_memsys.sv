// tb_wolf_boot_memsys.sv — BOOT SMOKE: the real TMS34010 core booting through
// wolf_memsys (wolf_mem + wolf_dma integrated), loading the umk3 program hex, and
// diffing the retired :maincpu PC stream against the MAME golden.
//
// Fork of tb_yunit_boot_memsys.sv adapted to the Wolf unit:
//   - reset vector 0xFF8178E0 (ROM-prep triple-match: hex @0xFFFFFFE0 == MAME
//     @0xFFFFFFE0 read == MAME :maincpu initial PC). First instr = 0x0360 DINT.
//   - wolf_memsys #(.ROM_WORDS(0x80000), .ROM_PROG_OFF(0)) — the whole
//     0xFF800000-0xFFFFFFFF window (0x80000 words) maps 1:1 to the maincpu region.
//   - int1 (wolf_dma.blit_irq / P0016) wired to the core's lint1_in.
//   - CMOS seeds to 0 (wolf_mem zeroes nvram in the sim `initial`).
//
// PC-diff gate: capture the CPU's instruction-fetch PC stream (one distinct PC per
// retired instruction, at the CORE_FETCH mem handshake) and compare it, in order,
// to mame-gospel/trace/umk3_main_pc.ref (8000 golden :maincpu PCs from reset). The
// FIRST mismatch = the frontier / next 34010-patch target (report PC + expected vs
// got). This pass MEASURES the frontier only — no core patches.
//
// Requires Questa (the core uses SV struct-literals iverilog can't parse — see
// run_questa.sh). Run: sim/run_questa_wolf_boot.sh.

`timescale 1ns/1ps
module tb_wolf_boot_memsys;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFF81_78E0;   // ROM-prep triple-match
  localparam int MAX_CYCLES = 4000000;
  localparam int NGOLD_MAX  = 8000;                            // golden ref length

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

  // Sound/PIC tap inputs: stubbed constants during CMOS-gated bring-up (wolf_mem
  // header) — the DCS/PIC cores are not integrated in this smoke.
  logic        snd_data_wr, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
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
    .ROM_HEX("build/umk3_maindata.hex"), .GFX_HEX("build/umk3_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0000),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
  );

  // ---- golden PC ref ----------------------------------------------------
  logic [31:0] gold [0:NGOLD_MAX-1];
  int ngold = 0;
  initial begin
    for (int i=0;i<NGOLD_MAX;i++) gold[i] = 32'hFFFF_FFFF;
    $readmemh("../../mame-gospel/trace/umk3_main_pc.ref", gold);
    // count populated entries (unread stay 0xFFFFFFFF sentinel)
    ngold = 0;
    for (int i=0;i<NGOLD_MAX;i++) if (gold[i] !== 32'hFFFF_FFFF) ngold = i+1;
    $display("golden PC ref: %0d entries, gold[0]=%08x gold[1]=%08x", ngold, gold[0], gold[1]);
  end

  // ---- capture the retired PC stream + diff -----------------------------
  int  cyc = 0, npc = 0, gi = 0;
  logic [31:0] last_fetch = '1;
  logic pc_hit_vector = 0, first_fetch_ok = 0, saw_illegal = 0;
  logic diverged = 0, matched_all = 0;
  logic [31:0] div_pc_got, div_pc_exp; int div_idx = -1;
  logic [31:0] max_pc = 0;

  // One entry per RETIRED INSTRUCTION, matching MAME's per-instruction golden.
  // The fetch event (CORE_FETCH & mem_req & mem_ack) fires once per instruction
  // opcode fetch (immediate words are fetched in other states). Count on its
  // RISING EDGE: a multi-cycle HELD fetch (ack held) collapses to one entry, but
  // a genuine loop re-fetch of the same PC (e.g. DSJS) counts EACH iteration —
  // exactly what MAME logs (the old `mem_addr != last_fetch` dedup wrongly
  // collapsed loop iterations, diverging on the first delay loop @FF817A70x100).
  logic fev_q = 1'b0;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    if (pc_w == RESET_PC_EXPECTED) pc_hit_vector <= 1'b1;
    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin  // rising edge = 1 retired instr
      if (mem_addr > max_pc) max_pc <= mem_addr;
      if (npc == 0 && mem_addr == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;
      // diff against the golden, in order, until the first mismatch or ref end.
      if (!diverged && !matched_all && gi < ngold) begin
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
      last_fetch <= mem_addr;
      npc <= npc + 1;
    end
  end

  initial begin
    repeat (8) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !diverged && !matched_all) @(posedge clk);
    // let a few more cycles settle
    repeat (10) @(posedge clk);
    $display("---- cyc=%0d retired_pcs=%0d matched=%0d max_pc=%08x final_pc=%08x",
             cyc, npc, gi, max_pc, pc_w);
    if (!first_fetch_ok)
      $display("FRONTIER: first fetch was not the reset vector %08x (got a different first PC)", RESET_PC_EXPECTED);
    else if (diverged)
      $display("FRONTIER: first PC divergence at golden index %0d: expected %08x, got %08x (opcode via unidasm of the ROM word at that PC)",
               div_idx, div_pc_exp, div_pc_got);
    else if (matched_all)
      $display("PASS: tb_wolf_boot_memsys — retired PC stream matches all %0d golden :maincpu PCs (reached io-poll cleanly through wolf_memsys)", ngold);
    else
      $display("FRONTIER: ran out of cycles after matching %0d/%0d golden PCs (no divergence yet; max_pc=%08x)", gi, ngold, max_pc);
    if (saw_illegal) $display("NOTE: an illegal opcode was flagged during the run");
    $finish;
  end

  initial begin #400000000; $display("FRONTIER: global timeout"); $finish; end
endmodule

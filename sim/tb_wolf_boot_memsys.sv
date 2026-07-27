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

`ifdef USE_SDRAM_RAM
  // DISCRIMINATING GATE (DESIGN-RULES.md §5): main RAM served from a behavioral SDRAM model via ram_sdram.
  logic [24:0] rsd_addr; logic [15:0] rsd_din, rsd_dout; logic [1:0] rsd_be; logic rsd_rd, rsd_wr, rsd_ack;
`endif

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    // NOTE: full-RAM default (0x40000). VERIFIED 2026-07-09: RAM_WORDS=0x20000 (the DE10 first-flash
    // fit size) ALSO reaches the io-poll matching all 8000 golden PCs — the early boot fits reduced RAM.
    .ROM_HEX("build/umk3_maindata.hex"), .GFX_HEX("nbahangt_empty_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    // {DSW, IN2, IN1, IN0} idle LIVE values, matching the fixed emu top + wolf_top:
    // DSW = 0xFD7D (field defaults 0xD47D | IPT_UNUSED active-low bits 0x2900,
    // midwunit.cpp:167-213; measured exp2b_iobreak.txt:3), IN2/IN1/IN0 = 0xFFFF
    // (all IP_ACTIVE_LOW inactive; exp2b_iobreak.txt:2,4,5).
    .inputs(64'hFD7D_FFFF_FFFF_FFFF), .game_profile(3'd3),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    // DCS idle stub (matches wolf_top): control_r idle = OUTPUT_EMPTY|INPUT_EMPTY
    // = 0x0C00 (dcs.cpp:174-175,1452; picpoll.txt low12=C00), data latch idle 0xFF.
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
`ifdef USE_SDRAM_RAM
    , .rsd_addr(rsd_addr), .rsd_din(rsd_din), .rsd_be(rsd_be), .rsd_rd(rsd_rd), .rsd_wr(rsd_wr)
    , .rsd_dout(rsd_dout), .rsd_ack(rsd_ack)
`endif
  );

`ifdef USE_SDRAM_RAM
  // ram_sdram field engine against a behavioral SDRAM model (LATENCY=6 -> latency-tolerance proof).
  // If ram_sdram's window/mask/RMW math is wrong, the boot's RAM values differ and the retired-PC
  // stream diverges before 8000 (coverage: reverting to BRAM RAM makes this PASS).
  sdram_model #(.AW(19), .LATENCY(6)) u_ram_sdram (
    .clk(clk), .rst(rst), .addr(rsd_addr[18:0]), .din(rsd_din), .be(rsd_be),
    .rd(rsd_rd), .wr(rsd_wr), .dout(rsd_dout), .ack(rsd_ack));
`endif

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

  // ---- ADDITIVE INSTRUMENTATION (measure-only; does NOT touch the PC-diff) ----
  // Goal: resolve the DATA divergence at CMP A0,A1 @FFB90080. The golden (MAME
  // main_jreq.tr) shows the FIRST arrival at FFB90080 has A0=A1=0x0000FFD7 (Z=1 ->
  // JREQ@FFB902A0 taken), built from a byte-sum checksum whose bytes come from
  // MOVB *A7 stack reads. The DUT is reported to reach FFB90080 with A0=0x0/A1=0xFFFF.
  //   (1) On the FFB90080 fetch, $display a NOTE: line with the DUT's A0/A1/ST
  //       (A0=u_core.u_regfile.a_regs[0], A1=a_regs[1], ST=u_core.u_status_reg.st_q).
  //   (2) Keep a ring of the last N CPU DATA READS served (state==CORE_MEMORY,
  //       mem_req&mem_ack&!mem_we) with addr+size+data+decoded region, and dump it
  //       at the FFB90080 fetch so we can see WHICH read returned 0x0 instead of
  //       the checksum bytes. Region decode mirrors wolf_mem.sv casez(a_q[31:20]).
  localparam int NRD = 32;
  logic [31:0] rd_addr [0:NRD-1];
  logic [31:0] rd_data [0:NRD-1];
  logic  [5:0] rd_sz   [0:NRD-1];
  logic [31:0] rd_pc   [0:NRD-1];
  int          rd_head = 0, rd_n = 0;
  logic dmev_q = 1'b0;
  logic dumped_jreq = 1'b0;

  // region name from a bit-address's high nibbles (mirror of wolf_mem decode).
  function automatic string rgn_name(input logic [31:0] ba);
    logic [11:0] hi = ba[31:20];
    casez (hi)
      12'h000,12'h001,12'h002,12'h003: rgn_name = "VRAM";
      12'h010,12'h011,12'h012,12'h013: rgn_name = "RAM";
      12'h014: rgn_name = ba[19] ? "CMOSEN" : "CMOS";
      12'h016: rgn_name = ba[19] ? "SOUND"  : "SECURITY";
      12'h018: rgn_name = ba[19] ? "PAL"    : "IO";
      12'h01a: rgn_name = "DMA";
      12'h01b: rgn_name = "CTRL";
      12'h02?,12'h03?,12'h04?,12'h05?,12'h06?: rgn_name = "GFX";
      12'hff8,12'hff9,12'hffa,12'hffb,12'hffc,12'hffd,12'hffe,12'hfff: rgn_name = "ROM";
      default: rgn_name = "NONE";
    endcase
  endfunction

  always @(posedge clk) if (!rst) begin
    // Capture each CPU DATA READ served on the rising edge of the CORE_MEMORY ack.
    dmev_q <= (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we) && !dmev_q) begin
      rd_addr[rd_head] <= mem_addr;
      rd_data[rd_head] <= mem_rdata;
      rd_sz  [rd_head] <= mem_size;
      rd_pc  [rd_head] <= pc_w;
      rd_head <= (rd_head + 1) % NRD;
      if (rd_n < NRD) rd_n <= rd_n + 1;
    end

    // On the FFB90080 fetch edge, dump A0/A1/ST + the read ring (once).
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFB9_0080 && !dumped_jreq) begin
      dumped_jreq <= 1'b1;
      $display("NOTE: === DUT @CMP A0,A1 FFB90080 (retired PC #%0d) ===", npc);
      $display("NOTE:   A0=%08x A1=%08x ST=%08x   (MAME golden: A0=0000FFD7 A1=0000FFD7 ST=80000830)",
               u_core.u_regfile.a_regs[0], u_core.u_regfile.a_regs[1], u_core.u_status_reg.st_q);
      $display("NOTE:   ---- last %0d CPU data reads (oldest->newest), addr=34010 bit-addr ----", rd_n);
      begin
        int base; base = (rd_head - rd_n + 2*NRD) % NRD;
        for (int k = 0; k < rd_n; k++) begin
          int idx; idx = (base + k) % NRD;
          $display("NOTE:   rd[%0d] pc=%08x addr=%08x sz=%0d data=%08x region=%s",
                   k, rd_pc[idx], rd_addr[idx], rd_sz[idx], rd_data[idx], rgn_name(rd_addr[idx]));
        end
      end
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

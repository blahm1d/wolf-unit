// tb_wolf_boot_dipgate.sv — ACCEPTANCE GATE for the Wolf io_r port-order fix
// (m_ports = {IN0, IN1, DSW, IN2}, midwunit.h:35 — case2=DSW/case3=IN2, NOT the
// donor Y/T-unit case2=IN2/case3=DSW) + the DCS idle stub (snd_stat=0x0C00,
// dcs.cpp:174-175,1452; snd_rdata=0xFF).
//
// Fork of tb_wolf_boot_memsys.sv. Keeps that TB's 8000-PC golden prefix diff
// UNWEAKENED (umk3_main_pc.ref, fresh CMOS), then keeps running to the DIP gate
// the cab dies on:
//   FFBA2190 MOVE @187FFA0h,A0,1  (DSW read — io_r case 2)
//   FFBA21C0 NOT A0 / FFBA21D0 ANDI 200h,A0 (bit9 = "Powerup Test", dip default
//            Off, midwunit.cpp:197-199)
//   FFBA2200 JANE FFBA5DD0h       (mame-gospel/trace/ffba20xx.txt:6-9)
// MAME (freshreg.tr:45656-45663): DSW reads 0xFD7D -> A0=0x200 at the JANE ->
// jump FFBA5DD0 -> FF817C00 -> CALLA FFBBEA30 (2nd PIC handshake, FFBBEC80 poll).
// MAME NEVER executes the FFBA6xxx power-up self-test leg on this path (0 PCs in
// the 5.16M-line fresh trace).
//
// DEFAULT (fix) mode — drives the FIXED live values (DSW=0xFD7D, snd 0x0C00/0xFF).
// PASS requires ALL of:
//   G1 prefix : all 8000 golden :maincpu PCs match, in order (inherited gate).
//   G2 gate   : retired PC FFBA2200 reached with A0 == 32'h00000200
//               (freshreg.tr:45659 — the NOT/ANDI of DSW=0xFD7D).
//   G3 skip   : the NEXT retired PC == FFBA5DD0 (freshreg.tr:45660), and NO
//               retired PC ever lands in the FFBA6xxx leg.
//   G4 march  : post-gate progression to FF817C00 (freshreg.tr:45663) and then
//               the 2nd PIC-handshake poll FFBBEC80 — the boot demonstrably
//               EXITS the era and enters the next boot phase.
//
// +define+CAB_REVERT (revert/cab-signature) mode — run against the PRE-FIX RTL
// (wolf_mem.sv with the swapped cases) driving the PRE-FIX top values
// (dsw=0xD47D at the DSW slot -> served at case3; case2 serves in2=0xFFFF;
// snd_stat=0, snd_rdata=0). PASS = the CAB SIGNATURE is reproduced:
//   R1 prefix : the 8000 golden PCs STILL match (documents why the old smoke
//               was green — the bug is invisible in the first 8000).
//   R2 gate   : FFBA2200 reached with A0 == 32'h00000000 (DSW read got 0xFFFF).
//   R3 leg    : next retired PC != FFBA5DD0 (JANE falls through) and a retired
//               PC lands in FFBA6xxx (the power-up self-test leg MAME never runs).
//   R4 loop   : in an observation window after leg entry: CPU gfx-window
//               (R_GFX, 0x02000000+) reads accumulate, blit_busy NEVER rises,
//               and the normal path (FFBA5DD0 / FF817C00) is never reached
//               = continuous gfx reads + zero blits + never exits (the cab).
//
// Requires Questa (SV struct-literals in the vendored 34010 core).
// Run: sim/run_questa_wolf_dipgate.sh [fix|revert]  (NEVER vsim directly —
// nodelocked license; the runner goes through questa_lock.sh).

`timescale 1ns/1ps
module tb_wolf_boot_dipgate;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFF81_78E0;
  localparam int NGOLD_MAX  = 8000;
`ifdef CAB_REVERT
  // The FFBA6xxx leg opens with a full-RAM 5A5A pattern test (unidasm FFBA6020-
  // FFBA6360: MOVI 5A5A5A5Ah / 0x8000-word write+verify blocks) BEFORE the
  // gfx-ROM checksum phase the cab loops in — budget for marching through it.
  localparam longint MAX_CYCLES = 300_000_000;
`else
  localparam longint MAX_CYCLES = 60_000_000;  // gate is ~46k MAME instrs deep (~10 CPI measured)
`endif
  localparam int GFX_FLOOR  = 100;             // revert: post-leg gfx-window read floor
  localparam int OBS_TAIL   = 1_000_000;       // revert: continuity window after the floor

  // milestone PCs (all gospel-cited in the header)
  localparam logic [31:0] PC_GATE   = 32'hFFBA_2200;  // JANE (ffba20xx.txt:9)
  localparam logic [31:0] PC_SKIP   = 32'hFFBA_5DD0;  // JANE target (freshreg.tr:45660)
  localparam logic [31:0] PC_MARCH1 = 32'hFF81_7C00;  // post-gate JA target (freshreg.tr:45663)
  localparam logic [31:0] PC_MARCH2 = 32'hFFBB_EC80;  // 2nd PIC-handshake poll head

`ifdef CAB_REVERT
  // PRE-FIX top values: Arcade-SmashTV.sv:435 dsw=16'hD47D + wolf_top.sv:256
  // snd ties 0. (On the pre-fix RTL the game's DSW read is served the IN2 slot.)
  localparam logic [63:0] INPUTS_TIE = 64'hD47D_FFFF_FFFF_FFFF;
  localparam logic [15:0] SND_STAT   = 16'h0000;
  localparam logic  [7:0] SND_RDATA  = 8'h00;
`else
  // FIXED live values: DSW=0xFD7D (midwunit.cpp:167-213 defaults 0xD47D |
  // IPT_UNUSED active-low bits 8/11/13 = 0x2900; measured exp2b_iobreak.txt:3),
  // DCS idle control_r = 0x0C00 (dcs.cpp:174-175,1452; picpoll.txt low12=C00).
  localparam logic [63:0] INPUTS_TIE = 64'hFD7D_FFFF_FFFF_FFFF;
  localparam logic [15:0] SND_STAT   = 16'h0C00;
  localparam logic  [7:0] SND_RDATA  = 8'hFF;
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

  // gfx source stub (blitter side; valid-by-return as in the boot smoke)
  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy, int1;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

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
    .lint1_in(int1)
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
    .inputs(INPUTS_TIE),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(SND_RDATA), .snd_stat(SND_STAT),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
  );

  // ---- golden PC ref (unchanged prefix gate) -----------------------------
  logic [31:0] gold [0:NGOLD_MAX-1];
  int ngold = 0;
  initial begin
    for (int i=0;i<NGOLD_MAX;i++) gold[i] = 32'hFFFF_FFFF;
    $readmemh("../../mame-gospel/trace/umk3_main_pc.ref", gold);
    ngold = 0;
    for (int i=0;i<NGOLD_MAX;i++) if (gold[i] !== 32'hFFFF_FFFF) ngold = i+1;
    $display("golden PC ref: %0d entries, gold[0]=%08x", ngold, gold[0]);
  end

  // ---- retired-PC stream + prefix diff + milestones ----------------------
  longint cyc = 0;
  int  npc = 0, gi = 0;
  logic first_fetch_ok = 0, saw_illegal = 0;
  logic diverged = 0, matched_all = 0;
  logic [31:0] div_pc_got, div_pc_exp; int div_idx = -1;

  // milestone state
  logic        gate_seen = 0;        // FFBA2200 retired
  logic [31:0] gate_a0   = 32'hDEADBEEF;
  logic        gate_next_valid = 0;  // next retired PC captured
  logic [31:0] gate_next_pc = 32'hDEADBEEF;
  logic        skip_seen = 0;        // FFBA5DD0 retired
  logic        march1_seen = 0;      // FF817C00 retired
  logic        march2_seen = 0;      // FFBBEC80 retired AFTER the gate
  logic        leg_seen = 0;         // any FFBA6xxx PC retired
  logic [31:0] leg_first_pc = 32'hDEADBEEF;
  longint      leg_cyc = 0;          // cyc at leg entry
  int          blit_rises = 0;
  logic        blit_q = 0;
  longint      gfx_reads = 0;        // CPU data reads from the gfx window (0x02xxxxxx+)
  longint      gfx_reads_at_leg = 0;
  logic        gfx_floor_hit = 0;    // revert: post-leg gfx reads reached GFX_FLOOR
  longint      gfx_floor_cyc = 0;
  longint      gfx_at_floor = 0;
  logic        done = 0;

  logic fev_q = 1'b0, dmev_q = 1'b0, pending_next = 1'b0;

  wire fetch_ev = (state_w == CORE_FETCH  && mem_req && mem_ack);
  wire dread_ev = (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we);
  // gfx CPU window = R_GFX (wolf_mem decode: bit-addr [31:20] in 0x020..0x06F)
  wire is_gfx_rd = (mem_addr[31:24] >= 8'h02) && (mem_addr[31:24] <= 8'h06);

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;

    blit_q <= blit_busy;
    if (blit_busy && !blit_q) blit_rises <= blit_rises + 1;

    dmev_q <= dread_ev;
    if (dread_ev && !dmev_q && is_gfx_rd) begin
      gfx_reads <= gfx_reads + 1;
      if (leg_seen && !gfx_floor_hit && (gfx_reads + 1 - gfx_reads_at_leg) >= GFX_FLOOR) begin
        gfx_floor_hit <= 1'b1;
        gfx_floor_cyc <= cyc;
        gfx_at_floor  <= gfx_reads + 1;
        $display("NOTE: leg gfx-window read floor (%0d) reached at cyc=%0d — the cab's continuous-gfx-read phase", GFX_FLOOR, cyc);
      end
    end

    fev_q <= fetch_ev;
    if (fetch_ev && !fev_q) begin                     // rising edge = 1 retired instr
      if (npc == 0 && mem_addr == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;
      // (G1/R1) golden prefix diff — UNCHANGED from tb_wolf_boot_memsys
      if (!diverged && !matched_all && gi < ngold) begin
        if (mem_addr !== gold[gi]) begin
          diverged   <= 1'b1;
          div_idx    <= gi;
          div_pc_got <= mem_addr;
          div_pc_exp <= gold[gi];
        end else begin
          gi <= gi + 1;
          if (gi + 1 >= ngold) begin
            matched_all <= 1'b1;
            $display("NOTE: prefix gate — matched all %0d golden PCs at cyc=%0d", ngold, cyc);
          end
        end
      end
      // (G2/R2) the DIP gate: capture A0 at the FFBA2200 fetch
      if (mem_addr == PC_GATE && !gate_seen) begin
        gate_seen <= 1'b1;
        gate_a0   <= u_core.u_regfile.a_regs[0];
        pending_next <= 1'b1;
        $display("NOTE: DIP gate FFBA2200 retired at npc=%0d cyc=%0d A0=%08x (MAME fix-path: 00000200, freshreg.tr:45659)",
                 npc, cyc, u_core.u_regfile.a_regs[0]);
      end else if (pending_next) begin
        pending_next    <= 1'b0;
        gate_next_valid <= 1'b1;
        gate_next_pc    <= mem_addr;
        $display("NOTE: next retired PC after the gate = %08x (MAME fix-path: FFBA5DD0, freshreg.tr:45660)", mem_addr);
      end
      if (mem_addr == PC_SKIP)   skip_seen   <= 1'b1;
      if (mem_addr == PC_MARCH1) march1_seen <= 1'b1;
      if (mem_addr == PC_MARCH2 && gate_seen) begin
        if (!march2_seen)
          $display("NOTE: post-gate 2nd PIC-handshake poll FFBBEC80 retired at npc=%0d cyc=%0d", npc, cyc);
        march2_seen <= 1'b1;
      end
      if (mem_addr[31:12] == 20'hFFBA6 && !leg_seen) begin
        leg_seen     <= 1'b1;
        leg_first_pc <= mem_addr;
        leg_cyc      <= cyc;
        gfx_reads_at_leg <= gfx_reads;
        $display("NOTE: FFBA6xxx power-up-test leg ENTERED at pc=%08x npc=%0d cyc=%0d (MAME never runs this leg)",
                 mem_addr, npc, cyc);
      end
      npc <= npc + 1;
    end

    if (cyc % 4_000_000 == 3_999_999)
      $display("NOTE: progress cyc=%0d npc=%0d gi=%0d pc=%08x gfx_reads=%0d blit_rises=%0d",
               cyc, npc, gi, pc_w, gfx_reads, blit_rises);
  end

  // ---- run control + verdict --------------------------------------------
`ifdef CAB_REVERT
  // Wait for the leg's gfx-read phase (the cab's steady state), then a continuity
  // tail — verdict only after both, or on budget exhaustion (diagnosable FAIL).
  wire outcome_ready = leg_seen && gfx_floor_hit && (cyc - gfx_floor_cyc >= OBS_TAIL);
`else
  wire outcome_ready = march2_seen;
`endif

  task automatic verdict();
    int fails = 0;
    $display("---- cyc=%0d retired=%0d prefix_matched=%0d/%0d diverged=%0d", cyc, npc, gi, ngold, diverged);
    $display("---- gate_seen=%0d gate_a0=%08x next=%08x skip=%0d march1=%0d march2=%0d leg=%0d(first=%08x)",
             gate_seen, gate_a0, gate_next_pc, skip_seen, march1_seen, march2_seen, leg_seen, leg_first_pc);
    $display("---- gfx_reads=%0d (at leg entry %0d) blit_rises=%0d illegal=%0d",
             gfx_reads, gfx_reads_at_leg, blit_rises, saw_illegal);
    if (!first_fetch_ok) begin fails++; $display("FAILCHK: first fetch != reset vector"); end
    if (diverged) begin
      fails++;
      $display("FAILCHK: golden prefix diverged at idx %0d: expected %08x got %08x", div_idx, div_pc_exp, div_pc_got);
    end
    if (!matched_all) begin fails++; $display("FAILCHK: golden prefix incomplete (%0d/%0d)", gi, ngold); end
`ifdef CAB_REVERT
    if (!gate_seen)                      begin fails++; $display("FAILCHK: R2 gate FFBA2200 never retired"); end
    if (gate_seen && gate_a0 !== 32'h0)  begin fails++; $display("FAILCHK: R2 A0 at gate = %08x (expected 00000000: DSW read served 0xFFFF)", gate_a0); end
    if (gate_next_valid && gate_next_pc === PC_SKIP)
                                         begin fails++; $display("FAILCHK: R3 JANE was TAKEN (skip path) — not the cab signature"); end
    if (!leg_seen)                       begin fails++; $display("FAILCHK: R3 FFBA6xxx leg never entered"); end
    if (skip_seen || march1_seen)        begin fails++; $display("FAILCHK: R4 normal path (FFBA5DD0/FF817C00) reached — leg exited"); end
    if (leg_seen && (gfx_reads - gfx_reads_at_leg) < GFX_FLOOR)
                                         begin fails++; $display("FAILCHK: R4 gfx-window reads did not accumulate in the leg (%0d)", gfx_reads - gfx_reads_at_leg); end
    if (gfx_floor_hit && (gfx_reads <= gfx_at_floor))
                                         begin fails++; $display("FAILCHK: R4 gfx reads stopped growing in the continuity tail (not continuous)"); end
    if (blit_rises != 0)                 begin fails++; $display("FAILCHK: R4 blitter ran (%0d rises) — cab shows ZERO blits", blit_rises); end
    if (fails == 0)
      $display("PASS: tb_wolf_boot_dipgate CAB_REVERT — cab signature reproduced in sim: DSW read served 0xFFFF -> A0=0 at FFBA2200 -> fell into FFBA6xxx power-up-test leg (entry %08x), %0d gfx-window reads (still climbing) and ZERO blits, never exited",
               leg_first_pc, gfx_reads - gfx_reads_at_leg);
`else
    if (!gate_seen)                          begin fails++; $display("FAILCHK: G2 gate FFBA2200 never retired"); end
    if (gate_seen && gate_a0 !== 32'h200)    begin fails++; $display("FAILCHK: G2 A0 at gate = %08x (expected 00000200 = NOT(0xFD7D)&0x200, freshreg.tr:45659)", gate_a0); end
    if (!gate_next_valid || gate_next_pc !== PC_SKIP)
                                             begin fails++; $display("FAILCHK: G3 JANE not taken to FFBA5DD0 (next=%08x)", gate_next_pc); end
    if (leg_seen)                            begin fails++; $display("FAILCHK: G3 FFBA6xxx leg entered (%08x) — MAME never runs it", leg_first_pc); end
    if (!march1_seen)                        begin fails++; $display("FAILCHK: G4 FF817C00 never retired"); end
    if (!march2_seen)                        begin fails++; $display("FAILCHK: G4 post-gate FFBBEC80 (2nd PIC handshake) never retired"); end
    if (fails == 0)
      $display("PASS: tb_wolf_boot_dipgate — 8000-PC golden prefix + DSW gate reads 0xFD7D (A0=00000200) + JANE taken to FFBA5DD0 + FFBA6xxx leg NEVER entered + boot marched to FF817C00 and the 2nd PIC handshake (FFBBEC80): the boot EXITS the era the cab wedged in");
`endif
    if (fails != 0) $display("FAIL: tb_wolf_boot_dipgate — %0d check(s) failed (see FAILCHK lines)", fails);
  endtask

  initial begin
    repeat (8) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !done && !diverged && !outcome_ready) @(posedge clk);
    repeat (10) @(posedge clk);
    if (cyc >= MAX_CYCLES) $display("NOTE: MAX_CYCLES budget exhausted before the outcome condition");
    verdict();
    $finish;
  end

  initial begin #1_000_000_000; $display("NOTE: global timeout"); verdict(); $finish; end
endmodule

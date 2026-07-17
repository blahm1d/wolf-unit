// tb_wolf_top_replay.sv — THE INTEGRATION DEBUGGER: run the REAL tms34010_core AGAINST the REAL
// wolf_memsys (wolf_mem's io_r/io_w bit-decode + wolf_dma register glue + the INTERNAL wolf_pic) and
// the REAL wolf_dcs_stub, on the IDENTICAL char-select code MAME ran, full-state diffed the same way
// tb_wolf_cpu_replay.sv / tb_wolf_cpu_build.sv do.
//
// WHY THIS TB EXISTS (do not re-litigate — see the two prior debuggers first):
//   tb_wolf_cpu_replay.sv and tb_wolf_cpu_build.sv both instantiate ONLY the bare tms34010_core, with
//   a hand-rolled FLAT-ARRAY memory model (rom[]/ram[]/nvram[]/iopal[]) that never routes through
//   wolf_mem's real io_r/io_w case decode, wolf_pic, wolf_dma's register FSM, or wolf_dcs_stub — so
//   neither has EVER tested the real address-decode/peripheral-glue RTL. This TB instantiates the real
//   wolf_memsys (which itself instantiates wolf_mem + wolf_dma + an INTERNAL wolf_pic) plus the real
//   wolf_dcs_stub (wired exactly as wolf_top.sv wires it), fed by the real ROM + a MAME RAM/CMOS/
//   PAL snapshot, and diffs the CPU's full architectural state every ROM read against an EXTENDED
//   MAME golden (top_capture.lua / mame-gospel/trace/top_full_state.txt) that reaches PAST the
//   char-select portrait-build's DCS status poll (34010 PC FFB5A310, mame-gospel/trace/
//   measure_inputs.txt: io_r case4 read 3x, val 1C00/1400/1C00 — a genuine data-dependent bounded
//   wait) and INTO the interrupt-paced blit-queue dispatch (X1/LINT1 vector 0xFFFFFFC0 fetches begin
//   ~line 37429 of the golden, well inside the 50000-entry window this TB loads).
//
// Seed point: PC==FF806FA0, A0==0x0102F080 (frame ~97 of char-select — the SAME seed instant as
// tb_wolf_cpu_build.sv's build_capture.lua, reused so the seed RAM/CMOS/PAL snapshot is a real,
// MAME-captured, self-consistent machine state, not synthesized). See mame-gospel/trace/
// top_capture.lua for the capture script (build_capture.lua's NMAX=12000 ROM-read cap and 240-frame
// window never reach FFB5A310 or the dispatch phase — confirmed by grep: 0 hits in the existing
// build_full_state.txt. top_capture.lua raises the ceiling to 2,000,000 reads / 900 frames; the
// produced golden was measured to include the FFB5A310 poll (3 hits) by golden line ~30068-30089 and
// the first X1-vector fetch by line ~37429, then trimmed to the first 50000 lines for a tractable sim).
//
// PIC WARM-SEED (read before assuming a divergence is real): wolf_pic's `stat` (io_r case4 bit12) and
// wolf_memsys's turnaround gate (`pic_cold`/`pic_gate`) are NOT part of MAME's cpu.state[] register
// dump — MAME's real PIC has been running (and settled WARM, status=1) for the ~97+ frames since boot,
// but a fresh RTL `rst` starts wolf_pic.stat=0 and wolf_memsys's turnaround gate COLD (865560-cycle
// one-shot delay, wolf_memsys.sv:374-388). Left unseeded, io_r case4 bit12 would read 0 in the RTL
// where MAME's golden implicitly assumes 1 (measure_inputs.txt's val=1C00/1400 both have bits[15:12]
// =0001), corrupting the register the poll's MOVE loads it into (A1, per wolf_dcs_stub.sv's header) —
// a HARNESS gap masquerading as a real divergence. So: force wolf_pic.stat=1 and the turnaround
// gate open (pic_cold=0, pic_gate=1) at the same seed point as the regfile, then release (matching
// the existing force-then-release convention; the flops hold until real bus traffic changes them).
//
// VERDICT: 0 real divergences through the poll + dispatch window => the wolf_mem/wolf_pic/wolf_dma/
// wolf_dcs_stub INTEGRATION is faithful, not just the bare CPU core. A real divergence at PC X => a
// genuine bug in the memory-system/peripheral glue that the bare-core debuggers could never see.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_top_replay;
  import tms34010_pkg::*;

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
  logic                        int1;         // wolf_dma.blit_irq (P0016) -> LINT1

  tms34010_core u_core (
    .clk(clk), .ce_cpu(1'b1), .ce_pix(1'b0), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(int1)
  );

  // ---- gfx source stub (unpacked-gfx byte fetch for the blitter): always-ack, echo the address in
  // the low byte. The blit COMMAND/duration is determined by width/height/command bits, not pixel
  // VALUES, and the blitter writes only to VRAM (never fed back into a CPU register) — a dummy source
  // cannot perturb the CPU-visible full-state diff. Same stub tb_wolf_boot_memsys.sv uses. ----------
  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  // ---- DCS sound-status stub (the module under test — replaces the OLD frozen 16'h0C00 constant
  // wolf_top.sv used to feed wolf_memsys.snd_stat directly) ------------------------------------------
  logic        snd_data_wr_w, snd_reset_w;
  logic [15:0] snd_stat_w;
  wolf_dcs_stub u_dcs_stub (
    .clk(clk), .rst(rst),
    .snd_reset(snd_reset_w), .snd_data_wr(snd_data_wr_w),
    .snd_stat(snd_stat_w)
  );

  logic        blit_busy, erase_busy;
  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("build/umk3_maindata.hex"), .GFX_HEX("build/umk3_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    // {DSW, IN2, IN1, IN0} idle values (same constant as tb_wolf_boot_memsys / wolf_top; the capture
    // held no directional input after coin+start, so idle matches the golden's actual conditions).
    .inputs(64'hFD7D_FFFF_FFFF_FFFF),
    .int1(int1),
    // DCS: route through the REAL wolf_dcs_stub (the thing under test), not a frozen constant.
    .snd_data_wr(snd_data_wr_w), .snd_data_o(), .snd_reset(snd_reset_w),
    .snd_rdata(8'hFF), .snd_stat(snd_stat_w),
    // Security PIC: wolf_memsys has an INTERNAL wolf_pic (u_pic) that already overrides these external
    // ports (wolf_mem.sv is wired to pic_rdata_int/pic_status_int, not these) — tie off, matching
    // tb_wolf_boot_memsys.
    .pic_wr(), .pic_wdata(), .pic_reset(),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
  );

  // ---- seed + golden (loaded once, in order) ----
  logic [31:0] a_seed [0:14];
  logic [31:0] b_seed [0:14];
  logic [31:0] sp_seed, st_seed, pc_seed;
  // wolf_dma register-file warm-seed (gi~31600 COMMAND-readback divergence investigation): MAME's
  // m_dma_register[18] (mame-gospel/midway/midtunit_v.h:120) is plain device state, zero-filled ONCE at
  // device_start (midtunit_v.cpp:59) and persisted thereafter (save_item, :214) -- exactly the same
  // "warm since boot, cold on our rst" shape as the PIC seed above. top_capture.lua now dumps raw
  // dma_r(i) i=0..15 (top_seed_dma.txt) at the SAME seed instant as top_seed_regs.txt. index 0 is
  // dma_r's offset-0->1 ALIAS (reads back COMMAND, not the true LRSKIP content -- unobservable via any
  // bus read, midtunit_v.cpp:638-645) so it is loaded but deliberately NOT forced below.
  logic [15:0] dma_seed [0:15];
  localparam int NG = 50200;
  logic [31:0] g_pc [0:NG-1];
  logic [31:0] g_st [0:NG-1];
  logic [31:0] g_a  [0:14][0:NG-1];
  logic [31:0] g_b  [0:14][0:NG-1];
  logic [31:0] g_sp [0:NG-1];
  int ngold = 0;

  initial begin : loader
    integer fh, gf; reg [8*12-1:0] tag; reg [31:0] v; int n;
    for (int i=0;i<15;i++) begin a_seed[i]='0; b_seed[i]='0; end
    for (int i=0;i<NG;i++) g_pc[i]=32'hFFFFFFFF;
    // seed_regs.txt is fixed-order: SEED_PC, ST, SP, A0..A14, B0..B14
    fh = $fopen("build/top_seed_regs.txt","r"); n = 0;
    if (fh==0) begin $display("FATAL: no top_seed_regs.txt"); $finish; end
    while (!$feof(fh)) begin
      if ($fscanf(fh," %s %h", tag, v)==2) begin
        if      (n==0) pc_seed = v;
        else if (n==1) st_seed = v;
        else if (n==2) sp_seed = v;
        else if (n>=3  && n<=17) a_seed[n-3]  = v;
        else if (n>=18 && n<=32) b_seed[n-18] = v;
        n++;
      end
    end
    $fclose(fh);
    // full-state golden: per ROM read  "PC ST A0..A14 B0..B14 SP"
    gf = $fopen("build/top_full_state.txt","r");
    if (gf==0) begin $display("FATAL: no top_full_state.txt"); $finish; end
    while (!$feof(gf) && ngold<NG) begin
      if ($fscanf(gf," %h %h", g_pc[ngold], g_st[ngold]) == 2) begin
        for (int k=0;k<15;k++) v = $fscanf(gf," %h", g_a[k][ngold]);
        for (int k=0;k<15;k++) v = $fscanf(gf," %h", g_b[k][ngold]);
        v = $fscanf(gf," %h", g_sp[ngold]);
        // MAME's core re-reads the current FILL/PIXBLT opcode while ST.PBX=1
        // to model restartable pixel-block continuations. This RTL keeps the
        // opcode internally and executes the same operation as one multi-cycle
        // instruction, so those bus reads have no RTL counterpart and are not
        // instruction-boundary states suitable for this differential replay.
        if (g_pc[ngold] != 32'hFFFFFFD0 && !g_st[ngold][ST_PBX_BIT])
          ngold++;   // also drop the phantom X1 vector-hi 16b half (see nadv() too)
      end
    end
    $fclose(gf);
    $display("loaded: seed PC-reg=%08h ST=%08h SP=%08h ; golden instrs=%0d first=%08h",
             pc_seed, st_seed, sp_seed, ngold, g_pc[0]);

    // wolf_dma regf[] warm-seed: "REG<i> <hex4>" lines, i=0..15, plus '#'-prefixed comment lines
    // (top_capture.lua's file header) that a fixed two-token %s/%h scan would mis-parse -- read whole
    // lines via $fgets/string and skip anything not matching "REG%d %h" exactly.
    for (int i=0;i<16;i++) dma_seed[i] = 16'h0000;
    begin
      integer dfh; string dline; int didx; int dval; int dn2;
      dfh = $fopen("build/top_seed_dma.txt","r");
      if (dfh==0) begin $display("FATAL: no top_seed_dma.txt"); $finish; end
      dn2 = 0;
      while (!$feof(dfh)) begin
        if ($fgets(dline, dfh)) begin
          if (dline.len() > 0 && dline.substr(0,0) != "#") begin
            if ($sscanf(dline, "REG%d %h", didx, dval) == 2 && didx>=0 && didx<=15) begin
              dma_seed[didx] = dval[15:0]; dn2++;
            end
          end
        end
      end
      $fclose(dfh);
      $display("loaded: wolf_dma regf seed (%0d entries) REG1(COMMAND)=%04h REG12=%04h REG13=%04h",
               dn2, dma_seed[1], dma_seed[12], dma_seed[13]);
    end

    // ---- backdoor-load the REAL wolf_mem arrays (hierarchical, AFTER wolf_mem's own zero-init /
    // ROM $readmemh, which run in its own `initial` at time 0 with no delay). The #0 yields once so
    // this resumes in a LATER zero-time slot, guaranteed after wolf_mem's un-delayed initial completes
    // (the same trick wolf_mem's own WOLF_CMOS_SEED/WOLF_NEARBLIT_SEED hooks rely on implicitly by
    // being IN that same initial block; here we are a separate TB-side block, so the explicit #0 is
    // what buys the ordering guarantee). ----------------------------------------------------------
    #0;
    // reset-vector override: boot straight to the first golden PC (same trick as tb_wolf_cpu_replay).
    u_sys.u_mem.rom[19'h7FFFE] = g_pc[0][15:0];
    u_sys.u_mem.rom[19'h7FFFF] = g_pc[0][31:16];
    // main RAM + CMOS: same seed instant as tb_wolf_cpu_build.sv (identical PC/A0 landmark).
    $readmemh("build/top_seed_ram.hex",  u_sys.u_mem.ram);
    $readmemh("build/top_seed_cmos.hex", u_sys.u_mem.nvram);
    // palette: top_seed_iopal.hex is the COMBINED IO+PAL capture (0x01800000-0x01900000, 0x10000
    // words) top_capture.lua dumped with a flat rd16 loop (mirroring build_capture.lua). wolf_mem
    // splits that range: IO (0x01800000-0x0187FFFF, words 0x0000-0x7FFF) is NOT memory-backed (io_r
    // computes it live from inputs/pic_status/snd_stat) — only the PAL half (0x01880000-0x018FFFFF,
    // words 0x8000-0xFFFF) is a real backing array (wolf_mem.pal[0..0x7FFF]).
    begin
      logic [15:0] iopal_tmp [0:65535];
      $readmemh("build/top_seed_iopal.hex", iopal_tmp);
      for (int i=0;i<32768;i++) u_sys.u_mem.pal[i] = iopal_tmp[32768+i];
    end
  end

  // ---- seed injection (force regfile+ST+SP at first FETCH; flops hold after release) ----
  // CONSTANT force indices (variable-index force is unreliable in Questa, vlog-13286).
  `define FA(i) force u_core.u_regfile.a_regs[i] = a_seed[i]
  `define FB(i) force u_core.u_regfile.b_regs[i] = b_seed[i]
  `define RA(i) release u_core.u_regfile.a_regs[i]
  `define RB(i) release u_core.u_regfile.b_regs[i]
  // wolf_dma regf[] warm-seed force/release (index 0 deliberately excluded -- see dma_seed comment).
  `define FD(i) force u_sys.u_dma.regf[i] = dma_seed[i]
  `define RD(i) release u_sys.u_dma.regf[i]
  bit seeded = 0;
  initial begin
    wait (rst==1'b0);
    wait (state_w==CORE_FETCH);
    seeded = 1;                       // enable the diff from the VERY first instruction fetch
    force u_core.u_status_reg.st_q = st_seed;
    force u_core.u_regfile.sp_q    = sp_seed;
    // Seed INTENB.X1E + INTENB.DIE (X1E per tb_wolf_cpu_replay.sv's rationale: MAME enabled the
    // DMA-done interrupt long before this seed point. DIE (display/vblank interrupt, bit10, a
    // routine ~60 Hz event the real game has had enabled since early boot) is ADDITIONALLY needed
    // here — this integration TB's window is long enough to cross a real vblank, and unlike
    // tb_wolf_cpu_replay.sv's narrower window, MAME's golden here does take a DI (vector
    // 0xFFFFFEA0) partway through. Both driven-from-golden the same way (see dispint_drv below).
    force u_core.u_io_regs.io_reg[IO_IDX_INTENB] = (16'h1 << INT_X1_BIT) | (16'h1 << INT_DI_BIT);
    // PIC WARM-SEED (see file header): the real machine's PIC has been warm since early boot; a fresh
    // RTL reset starts wolf_pic.stat=0 and wolf_memsys's turnaround gate COLD. Force both open so
    // io_r case4 bit12 reads 1 from the first instruction, matching MAME's implicit state at this
    // seed instant, instead of spuriously diverging on an un-seeded harness state.
    force u_sys.u_pic.stat  = 1'b1;
    force u_sys.pic_cold    = 1'b0;
    force u_sys.pic_gate    = 1'b1;
    `FA(0);`FA(1);`FA(2);`FA(3);`FA(4);`FA(5);`FA(6);`FA(7);`FA(8);`FA(9);`FA(10);`FA(11);`FA(12);`FA(13);`FA(14);
    `FB(0);`FB(1);`FB(2);`FB(3);`FB(4);`FB(5);`FB(6);`FB(7);`FB(8);`FB(9);`FB(10);`FB(11);`FB(12);`FB(13);`FB(14);
    `FD(1);`FD(2);`FD(3);`FD(4);`FD(5);`FD(6);`FD(7);`FD(8);`FD(9);`FD(10);`FD(11);`FD(12);`FD(13);`FD(14);`FD(15);
    $display("SEED injected @ first FETCH (A0=%08h A9=%08h B11=%08h SP=%08h ST=%08h dma_regf1(COMMAND)=%04h)",
             a_seed[0], a_seed[9], b_seed[11], sp_seed, st_seed, dma_seed[1]);
    repeat (2) @(posedge clk);
    release u_core.u_status_reg.st_q; release u_core.u_regfile.sp_q;
    release u_core.u_io_regs.io_reg[IO_IDX_INTENB];
    release u_sys.u_pic.stat; release u_sys.pic_cold; release u_sys.pic_gate;
    `RA(0);`RA(1);`RA(2);`RA(3);`RA(4);`RA(5);`RA(6);`RA(7);`RA(8);`RA(9);`RA(10);`RA(11);`RA(12);`RA(13);`RA(14);
    `RB(0);`RB(1);`RB(2);`RB(3);`RB(4);`RB(5);`RB(6);`RB(7);`RB(8);`RB(9);`RB(10);`RB(11);`RB(12);`RB(13);`RB(14);
    `RD(1);`RD(2);`RD(3);`RD(4);`RD(5);`RD(6);`RD(7);`RD(8);`RD(9);`RD(10);`RD(11);`RD(12);`RD(13);`RD(14);`RD(15);
    $display("SEED released; running vs golden (real wolf_memsys + wolf_dcs_stub, PIC + wolf_dma regf warm-seeded)");
  end

  // ---- ack-edge detector on the REAL request-valid interface (no custom mem FSM needed — wolf_memsys
  // holds mem_addr/mem_we/mem_size stable for the whole pending request, exactly like tb_wolf_boot_
  // memsys already relies on). One pulse per completed access. ----------------------------------------
  logic ack_prev = 1'b0;
  wire  ack_now  = mem_req && mem_ack;
  always @(posedge clk) if (!rst) ack_prev <= ack_now; else ack_prev <= 1'b0;
  wire  ack_edge = ack_now && !ack_prev;
  wire  l_isop   = (state_w == CORE_FETCH);   // sampled at the ack edge = instruction-boundary fetch

  // io_touched: cleared at each opcode-fetch ack, set if a subsequent (same-instruction) access before
  // the next opcode fetch reads a 34010 I/O register (0xC0000000-0x1FF, served internally by u_io_regs
  // from un-modeled video/io state) — same classification tb_wolf_cpu_replay.sv uses.
  logic io_touched = 1'b0;
  always @(posedge clk) if (!rst && ack_edge) begin
    if (l_isop) io_touched <= 1'b0;
    else if (mem_addr >= 32'hC0000000 && mem_addr < 32'hC0000200) io_touched <= 1'b1;
  end

  // ---- DMA register write log (same bring-up visibility tb_wolf_cpu_replay.sv had, now sourced from
  // the REAL wolf_dma via wolf_memsys's is_dma_now decode window) --------------------------------------
  int dmalog = 0;
  always @(posedge clk) if (!rst && ack_edge && mem_we && mem_addr[31:20]==12'h01A && dmalog<80) begin
    $display("DMAW addr=%08h data=%08h sz=%0d pc=%08h", mem_addr, mem_wdata, mem_size, pc_w);
    dmalog <= dmalog + 1;
  end

  // ---- ring buffer of ALL completed accesses (forensics: what did the CPU read right up to a
  // divergence? region-classified so a 34010-internal-IO or DMA-status read stands out). -------------
  localparam int RBN = 96;
  logic [31:0] rb_a [0:RBN-1];
  logic [31:0] rb_d [0:RBN-1];
  logic        rb_w [0:RBN-1];
  logic [31:0] rb_pc[0:RBN-1];
  int rb_h = 0;
  always @(posedge clk) if (!rst && ack_edge) begin
    rb_a[rb_h % RBN]  <= mem_addr;
    rb_d[rb_h % RBN]  <= mem_we ? mem_wdata : mem_rdata;
    rb_w[rb_h % RBN]  <= mem_we;
    rb_pc[rb_h % RBN] <= pc_w;
    rb_h <= rb_h + 1;
  end
  function automatic string rgn(input [31:0] a);
    if      (a >= 32'hFF800000)                        rgn = "ROM     ";
    else if (a >= 32'hC0000000 && a < 32'hC0000200)     rgn = "IO34010 ";
    else if (a >= 32'h02000000 && a <= 32'h06FFFFFF)    rgn = "GFXROM  ";
    else if (a >= 32'h01B00000 && a <= 32'h01B0001F)    rgn = "VCTRL   ";
    else if (a >= 32'h01A00000 && a <  32'h01B00000)    rgn = "DMA     ";
    else if (a >= 32'h01880000 && a <= 32'h018FFFFF)    rgn = "PALETTE ";
    else if (a >= 32'h01800000 && a <= 32'h0187FFFF)    rgn = "IO      ";
    else if (a >= 32'h01680000 && a <= 32'h0168001F)    rgn = "SOUND   ";
    else if (a >= 32'h01600000 && a <= 32'h0160001F)    rgn = "SECURITY";
    else if (a >= 32'h01400000 && a <= 32'h0145FFFF)    rgn = "CMOS    ";
    else if (a >= 32'h01000000 && a <  32'h01400000)    rgn = "RAM     ";
    else if (a <  32'h00400000)                         rgn = "VRAM    ";
    else                                                rgn = "OTHER   ";
  endfunction
  bit rb_dumped = 0;
  task automatic dump_ring;
    $display("---- ring buffer of last %0d accesses (oldest->newest) at first divergence ----", (rb_h<RBN)?rb_h:RBN);
    begin
      automatic int base, n, idx;
      n = (rb_h<RBN)?rb_h:RBN;
      base = (rb_h - n + 2*RBN) % RBN;
      for (int k=0;k<n;k++) begin
        idx = (base+k) % RBN;
        $display("  [%0d] %s %s @%08h = %08h  pc=%08h", k, rb_w[idx]?"WR":"rd", rgn(rb_a[idx]), rb_a[idx], rb_d[idx], rb_pc[idx]);
      end
    end
  endtask

  // ---- FULL-STATE diff state (declared here, ahead of the forensic trace below that reads `gi` —
  // Questa FSE 25.1std enforces declaration-before-use) ------------------------------------------------
  int gi = 0, matched = 0;
  bit diverged = 0, done = 0;
  // Drive the DMA-done (X1) interrupt from the golden: whenever the next expected golden PC is the
  // X1 vector, MAME took the interrupt there -> make the RTL take it too, regardless of whether the
  // REAL wolf_dma's blit-duration (real multi-cycle drawing) lines up with MAME's own blit-duration
  // model (it need not — only the instruction-level control flow is being diffed). Unlike the flat-
  // model debuggers, `int1` here is ALREADY a real wolf_memsys OUTPUT (wolf_dma.blit_irq) — a second
  // continuous `assign` would be a multi-driver error, so FORCE it (once, permanently) to track the
  // golden-driven expression instead, overriding wolf_dma's own genuine interrupt timing for the
  // purpose of this PC-fidelity diff (exactly the same override technique already used for the CPU
  // regfile/ST/SP, just applied to a net instead of a register).
  wire lint1_drv = seeded && !done && (gi < ngold) && (g_pc[gi] == 32'hFFFFFFC0);
  initial force int1 = lint1_drv;

  // Drive the DISPLAY (vblank, ~60 Hz) interrupt the SAME way: this TB has no video subsystem
  // (wolf_video_top isn't instantiated, ce_pix is tied low) so the CPU-core's internal HCOUNT/VCOUNT/
  // DPYINT generation (io_regs.u_video, gated on ce_pix) never advances and DPYINT never fires on its
  // own — a harness gap, not a wolf_mem/wolf_pic/wolf_dma bug (measured: golden index ~31579 takes a
  // real DI, vector 0xFFFFFEA0/INT_VEC_DI, which this TB's un-widened window would otherwise derail
  // on every time — confirmed by a run without this force diverging exactly there). Force the
  // INTPEND.DI bit (io_intpend[INT_DI_BIT], a plain output net of u_io_regs, same technique as int1
  // above) so the core takes the SAME interrupt at the SAME instruction boundary MAME did.
  wire dispint_drv = seeded && !done && (gi < ngold) && (g_pc[gi] == INT_VEC_DI);
  initial force u_core.io_intpend[INT_DI_BIT] = dispint_drv;

  // ---- interrupt-entry / DCS-poll forensics: trace cycle-by-cycle once we approach the golden index
  // window where FFB5A310 / the X1 vector live (measured at golden-capture time: poll ~30068-30089,
  // first X1 vector ~37429). Cheap — gated on gi range so it doesn't spam the whole 50000-entry run.
  int itr = 0;
  always @(posedge clk) if (!rst && seeded && gi >= 29900 && gi <= 30200 && itr < 400) begin
    $display("DCSTR gi=%0d pc=%08h state=%0d snd_stat=%04h pic_stat=%b io_touched=%b la=%08h we=%b ack=%b",
      gi, pc_w, state_w, snd_stat_w, u_sys.u_pic.stat, io_touched, mem_addr, mem_we, ack_now);
    itr <= itr + 1;
  end

  // The gi~31604 A0=0x01A0 divergence was root-caused this session with a temporary bus-level trace
  // (now removed): wolf_dma/wolf_mem/wolf_memsys's DMA decode is FAITHFUL — the DMA-FSM's reg_rdata is
  // bit-exact vs MAME (0x6002) at the ack cycle. The bug is upstream in tms34010_core.sv: mv_load_data
  // (~line 1344-1368, feeding INSTR_MOVE_FIELD_LOAD/MOVE_OFF_LOAD/MOVE_ABS_LOAD's rf_wr_data) is a pure
  // `always_comb` off the LIVE mem_rdata_eff with no capture register, but rf_wr_en (line ~1513) only
  // fires a cycle later at state_q==CORE_WRITEBACK -- one cycle AFTER the mem_ack pulse that
  // docs/architecture.md:178 defines as the sole "data valid" cycle. By CORE_WRITEBACK the bus has
  // already moved on to the next fetch, so the register file captures stale/wrong data. Every OTHER
  // memory-consuming path in this core (imm_lo_q/imm_hi_q, move_data_q, popped_pc_q/popped_st_q,
  // pix_dest_q, fill_dest_q, pblt_src_pix_q/pblt_dst_pix_q, line_dest_q, drav_dest_q) latches
  // mem_rdata_eff into a dedicated `_q` register AT the ack cycle -- this iclass is the one exception.
  // NOT a wolf_dma/wolf_mem/wolf_memsys bug, NOT a harness gap -- a genuine tms34010_core defect,
  // out of scope to fix in this TB session (belongs to rtl/tms34010's own disciplined workflow +
  // regression suite). See this session's report for the full evidence trail.

  integer rbad;
  logic [31:0] op_pc_q = 32'hFFFFFFFF;   // PC of the PREVIOUS opcode fetch = the CULPRIT of a state diff
  task automatic showdiv(input string fld, input [31:0] mv, input [31:0] rv);
    $display("############################################################");
    $display("DIVERGE read#%0d  field=%s  MAME=%08h  RTL=%08h", gi, fld, mv, rv);
    $display("   detected at fetch @%08h ; CULPRIT = the instruction fetched @%08h", mem_addr, op_pc_q);
    $display("   (%0d reads matched)", matched);
    if (u_core.u_status_reg.st_q !== g_st[gi]) $display("     ST  MAME=%08h RTL=%08h <DIFF", g_st[gi], u_core.u_status_reg.st_q);
    if (u_core.u_regfile.sp_q     !== g_sp[gi]) $display("     SP  MAME=%08h RTL=%08h <DIFF", g_sp[gi], u_core.u_regfile.sp_q);
    for (int k=0;k<15;k++) if (u_core.u_regfile.a_regs[k] !== g_a[k][gi]) $display("     A%0d MAME=%08h RTL=%08h <DIFF", k, g_a[k][gi], u_core.u_regfile.a_regs[k]);
    for (int k=0;k<15;k++) if (u_core.u_regfile.b_regs[k] !== g_b[k][gi]) $display("     B%0d MAME=%08h RTL=%08h <DIFF", k, g_b[k][gi], u_core.u_regfile.b_regs[k]);
    $display("############################################################");
  endtask
  // PHANTOM HIGH-HALF skip (generalized from tb_wolf_cpu_build.sv): MAME logs a 32-bit ROM read as TWO
  // 16-bit golden entries (addr, addr+0x10) but the RTL performs ONE 32-bit access at the low addr —
  // when the RTL matches g_pc[gi] with a >16-bit read AND the next golden entry is la+0x10, advance gi
  // by 2 (that next entry is a phantom the RTL will never produce).
  function automatic int nadv(input [31:0] cur_la, input int cur_lsz, input int cur_gi);
    if (cur_lsz > 16 && (cur_gi+1 < ngold) && (g_pc[cur_gi+1] === (cur_la + 32'h10))) nadv = 2;
    else nadv = 1;
  endfunction
  int miss = 0;
  int n_div = 0, n_io = 0, n_real = 0;
  logic [31:0] real_pc [0:63];
  logic        rsync_go = 0;
  int          rs_gi = 0, rs_cnt = 0;
  bit          bad;
  // WORD-ALIGNED match key: MAME's romtap reports the PHYSICAL bus address of a program-space
  // access, and the real TMS34010's external bus is 16-bit-WORD-granular — a byte-wide MOVB/MOVX
  // through an odd-bit-offset pointer (e.g. *A6 with A6's bit-address ending in 0x8, the classic
  // NUL-terminated string-scan idiom: MOVB *A6,A0 / ADDK 8h,A6 / MOVE A0,A0 / JRNE, confirmed via
  // MAME dasm at FFB6E410 in mame-gospel/trace/dasm_out.txt) still only fetches the CONTAINING
  // 16-bit word, so MAME logs the WORD-ALIGNED address for BOTH the even and odd byte of that word
  // (measured: golden line ~21424 AND ~21429 both log off=FFA69C30 while A6 reads FFA69C30 then
  // FFA69C38 — the odd byte of the SAME word, extracted internally, never hits the bus as its own
  // transaction). The RTL's `mem_addr` is the CPU-core's BIT address (this project's whole memory
  // system is bit-addressed — wolf_mem.sv itself does `widx=a_q[31:4]` to get the identical word).
  // Comparing the raw bit address against MAME's word-granular log is a HARNESS key mismatch, not a
  // memsys bug — mask both down to word alignment for the MATCH KEY only; the actual field decode
  // elsewhere (wolf_mem, the register/flag diff below) stays fully bit-precise and unaffected.
  wire [31:0] mem_addr_w = {mem_addr[31:4], 4'b0000};
  always @(posedge clk) if (!rst && seeded && !done) begin
    if (ack_edge && !mem_we && mem_addr >= 32'hFF800000 && gi < ngold) begin
      if (mem_addr_w === g_pc[gi]) begin
        miss <= 0;
        if (l_isop) begin
          op_pc_q <= mem_addr;
          rbad = -1;
          for (int k=0;k<15;k++) begin
            if (rbad<0 && u_core.u_regfile.a_regs[k] !== g_a[k][gi]) rbad = k;
            if (rbad<0 && u_core.u_regfile.b_regs[k] !== g_b[k][gi]) rbad = 100+k;
          end
          bad = (u_core.u_status_reg.st_q !== g_st[gi]) || (u_core.u_regfile.sp_q !== g_sp[gi]) || (rbad>=0);
          if (bad) begin
            n_div <= n_div + 1;
            if (io_touched) n_io <= n_io + 1;
            else begin if (n_real<64) real_pc[n_real] <= op_pc_q; n_real <= n_real + 1; end
            if (n_div < 20) begin
              if      (u_core.u_status_reg.st_q !== g_st[gi]) showdiv("ST", g_st[gi], u_core.u_status_reg.st_q);
              else if (u_core.u_regfile.sp_q     !== g_sp[gi]) showdiv("SP", g_sp[gi], u_core.u_regfile.sp_q);
              else if (rbad<100) showdiv($sformatf("A%0d",rbad), g_a[rbad][gi], u_core.u_regfile.a_regs[rbad]);
              else               showdiv($sformatf("B%0d",rbad-100), g_b[rbad-100][gi], u_core.u_regfile.b_regs[rbad-100]);
              $display("   >>> class = %s", io_touched ? "IO-GAP (34010 io/video reg, NOT a cpu bug)" : "REAL cpu divergence");
            end
            rs_gi <= gi; rsync_go <= 1'b1;      // resync RTL -> golden[gi], continue
          end
          matched <= matched + 1; gi <= gi + nadv(mem_addr_w,int'(mem_size),gi); if (gi+nadv(mem_addr_w,int'(mem_size),gi) >= ngold) done <= 1;
        end else begin
          matched <= matched + 1; gi <= gi + nadv(mem_addr_w,int'(mem_size),gi); if (gi+nadv(mem_addr_w,int'(mem_size),gi) >= ngold) done <= 1;
        end
      end else begin
        miss <= miss + 1;
        // 16: a driven X1 interrupt entry needs a few extra reads to realign on 0xFFFFFFC0, and the
        // REAL blit engine's actual multi-cycle duration (vs MAME's own blit-duration model) can add a
        // few extra busy-poll iterations at a DMA-status read; a real control-flow split is unbounded.
        if (miss >= 16 && !diverged) begin
          showdiv("PC(no-align)", g_pc[gi], mem_addr);
          dump_ring();
          if (n_real<64) real_pc[n_real] <= op_pc_q;  n_real <= n_real + 1;  n_div <= n_div + 1;
          diverged <= 1;
        end
      end
    end
  end
  // resync FSM: force golden[rs_gi] into ST/SP/regfile for 2 cycles, then release (flops hold)
  `define RSFA(i) force u_core.u_regfile.a_regs[i] = g_a[i][rs_gi]
  `define RSFB(i) force u_core.u_regfile.b_regs[i] = g_b[i][rs_gi]
  `define RSRA(i) release u_core.u_regfile.a_regs[i]
  `define RSRB(i) release u_core.u_regfile.b_regs[i]
  always @(posedge clk) begin
    if (rsync_go && rs_cnt==0) begin
      force u_core.u_status_reg.st_q = g_st[rs_gi];
      force u_core.u_regfile.sp_q    = g_sp[rs_gi];
      `RSFA(0);`RSFA(1);`RSFA(2);`RSFA(3);`RSFA(4);`RSFA(5);`RSFA(6);`RSFA(7);`RSFA(8);`RSFA(9);`RSFA(10);`RSFA(11);`RSFA(12);`RSFA(13);`RSFA(14);
      `RSFB(0);`RSFB(1);`RSFB(2);`RSFB(3);`RSFB(4);`RSFB(5);`RSFB(6);`RSFB(7);`RSFB(8);`RSFB(9);`RSFB(10);`RSFB(11);`RSFB(12);`RSFB(13);`RSFB(14);
      rs_cnt <= 1;
    end else if (rs_cnt==1) rs_cnt <= 2;
    else if (rs_cnt==2) begin
      release u_core.u_status_reg.st_q; release u_core.u_regfile.sp_q;
      `RSRA(0);`RSRA(1);`RSRA(2);`RSRA(3);`RSRA(4);`RSRA(5);`RSRA(6);`RSRA(7);`RSRA(8);`RSRA(9);`RSRA(10);`RSRA(11);`RSRA(12);`RSRA(13);`RSRA(14);
      `RSRB(0);`RSRB(1);`RSRB(2);`RSRB(3);`RSRB(4);`RSRB(5);`RSRB(6);`RSRB(7);`RSRB(8);`RSRB(9);`RSRB(10);`RSRB(11);`RSRB(12);`RSRB(13);`RSRB(14);
      rsync_go <= 1'b0; rs_cnt <= 0;
    end
  end

  initial begin
    repeat (40) @(posedge clk);
    rst <= 1'b0;
    wait (diverged || done);
    repeat (20) @(posedge clk);
    $display("=====================================================================");
    $display("CENSUS over %0d/%0d golden instructions (INTEGRATION: real wolf_memsys+wolf_dcs_stub, resync-on-divergence):", matched, ngold);
    $display("  total divergences    = %0d", n_div);
    $display("  IO-GAP (34010 io/video reg reads — harness, NOT cpu bugs) = %0d", n_io);
    $display("  REAL divergences     = %0d", n_real);
    if (n_real > 0) begin
      $display("  REAL-divergence culprit PCs (first %0d):", (n_real<64)?n_real:64);
      for (int k=0; k < ((n_real<64)?n_real:64); k++) $display("     @%08h", real_pc[k]);
    end
    if (n_real==0 && !diverged)
      $display("RESULT: PASS — the REAL wolf_memsys (wolf_mem decode + wolf_dma + wolf_pic) + wolf_dcs_stub are FAITHFUL to MAME across the whole window, incl. the FFB5A310 DCS poll and the X1-interrupt dispatch transition — remaining diffs are ALL io/video harness gaps.");
    else if (diverged)
      // gi~31604 root-caused this session (see file header + the A0=0x01A0 comment above the resync
      // logic): wolf_mem/wolf_dma/wolf_memsys's DMA decode is bit-exact vs MAME at the ack cycle --
      // the actual bug is a tms34010_core.sv writeback-timing defect (mv_load_data, ~line 1344-1368),
      // NOT the memsys/peripheral glue. Left generic below since a DIFFERENT unrelated split could
      // still land here in a future run; check the culprit PC before assuming it's the same bug.
      $display("RESULT: stopped at an unrealigned PC split @read#%0d (real control-flow bug -- root-cause it, don't assume memsys/peripheral glue).", gi);
    else
      $display("RESULT: %0d REAL divergences remain (culprit PCs above) + %0d io-gaps.", n_real, n_io);
    $display("=====================================================================");
    $finish;
  end
  initial begin #200_000_000; $display("TIMEOUT matched=%0d n_div=%0d n_io=%0d n_real=%0d gi=%0d",matched,n_div,n_io,n_real,gi); $finish; end
endmodule
`default_nettype wire

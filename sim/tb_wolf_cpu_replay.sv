// tb_wolf_cpu_replay.sv — THE DEBUGGER: run the REAL tms34010_core against MAME, ROM-read by
// ROM-read, on the IDENTICAL char-select code, and report the first divergence.
//
//  - Boot the core (via an overridden reset vector) to MAME's first golden PC.
//  - Seed A0-14/B0-14/SP/ST from seed_regs.txt (forced at the first fetch; the flops hold the
//    seeded values after release until the core overwrites them).
//  - Serve REAL program ROM (umk3_maindata.hex @0xFF800000) + MAME's RAM snapshot
//    (seed_ram.hex @0x01000000). DMA busy reads return 0 (instant blit, EXACTLY like MAME), so the
//    CPU follows the SAME control flow MAME did — any PC divergence is a CPU bug, not blitter speed.
//  - Diff every ROM-region read against MAME's golden_pc.txt.
//
// VERDICT:  matches through the portrait writes  => CPU faithful, portraits ARE issued, absence is
//           downstream (blitter), objectively.   diverges at PC X => a real CPU/ISA bug at X.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_cpu_replay;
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

  // DMA-done (X1/LINT1) interrupt driven FROM the golden: MAME takes the interrupt whenever the
  // next expected golden PC is the X1 vector 0xFFFFFFC0 (INT_VEC_X1). Asserting lint1 there makes
  // the RTL take it at the SAME instruction boundary MAME did, so it follows into the dma_irq
  // handler (which fires the next queued blit). Without this the lean model diverges at the first
  // blit-completion interrupt (~read#1535). Held until gi advances past the vector (RTL took it).
  logic lint1_drv;

  tms34010_core u_core (
    .clk(clk), .ce_cpu(1'b1), .ce_pix(1'b0), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(lint1_drv)
  );

  // ---- backing stores (real ROM + MAME snapshots of RAM / CMOS / IO+palette) ----
  localparam int ROM_WORDS   = 32'h80000;
  localparam int RAM_WORDS   = 32'h10000;   // 0x01000000
  localparam int CMOS_WORDS  = 32'h6000;    // 0x01400000 (NVRAM)
  localparam int IOPAL_WORDS = 32'h10000;   // 0x01800000 (IO + palette)
  logic [15:0] rom   [0:ROM_WORDS-1];
  logic [15:0] ram   [0:RAM_WORDS-1];
  logic [15:0] nvram  [0:CMOS_WORDS-1];
  logic [15:0] iopal [0:IOPAL_WORDS-1];
  localparam [27:0] ROM_WBASE   = 28'hFF80000;   // 0xFF800000>>4
  localparam [27:0] RAM_WBASE   = 28'h0100000;   // 0x01000000>>4
  localparam [27:0] CMOS_WBASE  = 28'h0140000;   // 0x01400000>>4
  localparam [27:0] IOPAL_WBASE = 28'h0180000;   // 0x01800000>>4

  function automatic [15:0] rdword(input [27:0] widx);
    logic [27:0] r;
    if      (widx >= ROM_WBASE   && widx < ROM_WBASE  +ROM_WORDS)   begin r=widx-ROM_WBASE;   rdword=rom[r[18:0]];   end
    else if (widx >= RAM_WBASE   && widx < RAM_WBASE  +RAM_WORDS)   begin r=widx-RAM_WBASE;   rdword=ram[r[15:0]];   end
    else if (widx >= CMOS_WBASE  && widx < CMOS_WBASE +CMOS_WORDS)  begin r=widx-CMOS_WBASE;  rdword=nvram[r[14:0]];  end
    else if (widx >= IOPAL_WBASE && widx < IOPAL_WBASE+IOPAL_WORDS) begin r=widx-IOPAL_WBASE; rdword=iopal[r[15:0]]; end
    else rdword = 16'h0000;
  endfunction

  // region-aware single-word write (RAM/CMOS/palette are memory; elsewhere ignored)
  task automatic wrw(input [27:0] w, input [15:0] d);
    if      (w >= RAM_WBASE   && w < RAM_WBASE  +RAM_WORDS)   ram  [w-RAM_WBASE]   = d;
    else if (w >= CMOS_WBASE  && w < CMOS_WBASE +CMOS_WORDS)  nvram [w-CMOS_WBASE]  = d;
    else if (w >= IOPAL_WBASE && w < IOPAL_WBASE+IOPAL_WORDS) iopal[w-IOPAL_WBASE] = d;
  endtask

  // ---- seed + golden (loaded once, in order) ----
  logic [31:0] a_seed [0:14];
  logic [31:0] b_seed [0:14];
  logic [31:0] sp_seed, st_seed, pc_seed;
  localparam int NG = 15200;
  logic [31:0] g_pc [0:NG-1];
  logic [31:0] g_st [0:NG-1];
  logic [31:0] g_a  [0:14][0:NG-1];
  logic [31:0] g_b  [0:14][0:NG-1];
  logic [31:0] g_sp [0:NG-1];
  int ngold = 0;

  initial begin : loader
    integer fh, gf; reg [8*12-1:0] tag; reg [31:0] v; int n;
    $readmemh("build/umk3_maindata.hex", rom);
    $readmemh("build/seed_ram.hex", ram);
    $readmemh("build/seed_cmos.hex", nvram);
    $readmemh("build/seed_iopal.hex", iopal);
    for (int i=0;i<15;i++) begin a_seed[i]='0; b_seed[i]='0; end
    for (int i=0;i<NG;i++) g_pc[i]=32'hFFFFFFFF;
    // seed_regs.txt is fixed-order: SEED_PC, ST, SP, A0..A14, B0..B14
    fh = $fopen("build/seed_regs.txt","r"); n = 0;
    if (fh==0) begin $display("FATAL: no seed_regs"); $finish; end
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
    gf = $fopen("build/full_state.txt","r");
    if (gf==0) begin $display("FATAL: no full_state.txt"); $finish; end
    while (!$feof(gf) && ngold<NG) begin
      if ($fscanf(gf," %h %h", g_pc[ngold], g_st[ngold]) == 2) begin
        for (int k=0;k<15;k++) v = $fscanf(gf," %h", g_a[k][ngold]);
        for (int k=0;k<15;k++) v = $fscanf(gf," %h", g_b[k][ngold]);
        v = $fscanf(gf," %h", g_sp[ngold]);
        // DROP the phantom X1 interrupt-vector-hi read (0xFFFFFFD0): MAME logs the 32-bit vector
        // fetch as two 16-bit reads (0xFFFFFFC0 + 0xFFFFFFD0) but the RTL does it in ONE 32-bit
        // access at 0xFFFFFFC0, so 0xFFFFFFD0 never appears in the RTL stream. Keeping it stalls
        // the subsequence alignment at every DMA-done interrupt.
        if (g_pc[ngold] != 32'hFFFFFFD0) ngold++;
      end
    end
    $fclose(gf);
    // boot the core to the FIRST golden PC via the reset vector @0xFFFFFFE0 (rom words 0x7FFFE/F)
    rom[19'h7FFFE] = g_pc[0][15:0];
    rom[19'h7FFFF] = g_pc[0][31:16];
    $display("loaded: seed PC-reg=%08h ST=%08h SP=%08h ; golden instrs=%0d first=%08h",
             pc_seed, st_seed, sp_seed, ngold, g_pc[0]);
  end

  // ---- mem FSM (1-cycle ack, bit-field access, region decode; DMA busy=0 + trigger capture) ----
  typedef enum logic {M_IDLE, M_ACK} mst_t;
  mst_t mst = M_IDLE;
  logic [ADDR_WIDTH-1:0]       la; logic lwe; logic [DATA_WIDTH-1:0] lwd; logic [FIELD_SIZE_WIDTH-1:0] lsz;
  logic                        l_isop;    // this access was an OPCODE fetch (state==CORE_FETCH) = instr boundary
  logic                        io_touched = 0;   // set when the current instruction reads a 34010 io reg (0xC000_01xx)
  int n_ptrig = 0, n_ptrig6 = 0;
  int dmalog = 0;   // capped log of every DMA-register WRITE (reg num + data) to see the blit setup+trigger

  always @(posedge clk) begin
    if (rst) begin mst <= M_IDLE; mem_ack <= 1'b0; mem_rdata <= '0; end
    else begin
      case (mst)
        M_IDLE: begin
          mem_ack <= 1'b0;
          if (mem_req && !mem_ack) begin la<=mem_addr; lwe<=mem_we; lwd<=mem_wdata; lsz<=mem_size;
                                         l_isop<=(state_w==CORE_FETCH); mst<=M_ACK; end
        end
        M_ACK: begin : ack
          automatic logic [27:0] widx = la[ADDR_WIDTH-1:4];
          automatic int          boff = int'(la[3:0]);
          automatic int          sz   = int'(lsz);
          automatic logic [47:0] win  = {rdword(widx+28'd2), rdword(widx+28'd1), rdword(widx)};
          automatic logic [47:0] rmask= (48'd1 << sz) - 48'd1;
          automatic logic [47:0] smask= rmask << boff;
          automatic int          last = boff + sz - 1;
          automatic logic [47:0] merged;
          mem_ack <= 1'b1;
          // io_touched: cleared at each opcode fetch, set if the instruction reads a 34010 I/O reg
          // (0xC0000000-1FF, served internally by u_io_regs from un-modeled video/io state)
          if      (l_isop)                                   io_touched <= 1'b0;
          else if (la >= 32'hC0000000 && la < 32'hC0000200)  io_touched <= 1'b1;
          if (la >= 32'h01A00000 && la < 32'h01A80100) begin           // DMA regs (+mirror): busy=0
            automatic int rn = int'((la >> 4) & 32'h1f);
            // COMMAND (reg 1) trigger: either a 16-bit write to reg 1 (bit15=lwd[15]), OR the HIGH
            // half of a 32-bit write to reg 0 — the 34010 writes the DMA regs as 32-bit PAIRS
            // (reg0=LRSKIP low, reg1=COMMAND high). Portrait class = COMMAND bit6 (lwd[22] in the pair).
            if (lwe && rn==1 && lwd[15]) begin n_ptrig<=n_ptrig+1; if (lwd[6]) n_ptrig6<=n_ptrig6+1; end
            if (lwe && rn==0 && lsz>16 && lwd[31]) begin n_ptrig<=n_ptrig+1; if (lwd[22]) n_ptrig6<=n_ptrig6+1; end
            if (lwe && dmalog < 80) begin
              $display("DMAW reg=%0d addr=%08h data=%04h  pc=%08h", rn, la, lwd, pc_w);
              dmalog <= dmalog + 1;
            end
            mem_rdata <= '0;
          end else if (lwe) begin
            merged = (win & ~smask) | (({16'h0, lwd} << boff) & smask);
            wrw(widx,        merged[15:0]);
            if (last>=16) wrw(widx+28'd1, merged[31:16]);
            if (last>=32) wrw(widx+28'd2, merged[47:32]);
            mem_rdata <= '0;
          end else mem_rdata <= 32'((win >> boff) & rmask);
          mst <= M_IDLE;
        end
      endcase
    end
  end

  // ---- seed injection (force regfile+ST at first FETCH; flops hold after release) ----
  // CONSTANT force indices (variable-index force is unreliable in Questa, vlog-13286).
  `define FA(i) force u_core.u_regfile.a_regs[i] = a_seed[i]
  `define FB(i) force u_core.u_regfile.b_regs[i] = b_seed[i]
  `define RA(i) release u_core.u_regfile.a_regs[i]
  `define RB(i) release u_core.u_regfile.b_regs[i]
  bit seeded = 0;
  initial begin
    wait (rst==1'b0);
    wait (state_w==CORE_FETCH);
    seeded = 1;                       // enable the diff from the VERY first instruction fetch
    force u_core.u_status_reg.st_q = st_seed;
    force u_core.u_regfile.sp_q    = sp_seed;
    // Seed INTENB.X1E: MAME enabled the DMA-done interrupt BEFORE this seed point (it takes X1
    // interrupts during the draw), but the RTL's io_reg resets to 0 -> X1E=0 -> it would refuse
    // every driven X1 interrupt. Force X1E on, then release so the CPU's own INTENB writes (the
    // dma_irq enable/disable per queue state) manage it thereafter. IE is already in the seeded ST.
    force u_core.u_io_regs.io_reg[IO_IDX_INTENB] = (16'h1 << INT_X1_BIT);
    `FA(0);`FA(1);`FA(2);`FA(3);`FA(4);`FA(5);`FA(6);`FA(7);`FA(8);`FA(9);`FA(10);`FA(11);`FA(12);`FA(13);`FA(14);
    `FB(0);`FB(1);`FB(2);`FB(3);`FB(4);`FB(5);`FB(6);`FB(7);`FB(8);`FB(9);`FB(10);`FB(11);`FB(12);`FB(13);`FB(14);
    $display("SEED injected @ first FETCH (A0=%08h A9=%08h B11=%08h SP=%08h ST=%08h)",
             a_seed[0], a_seed[9], b_seed[11], sp_seed, st_seed);
    repeat (2) @(posedge clk);
    release u_core.u_status_reg.st_q; release u_core.u_regfile.sp_q;
    release u_core.u_io_regs.io_reg[IO_IDX_INTENB];
    `RA(0);`RA(1);`RA(2);`RA(3);`RA(4);`RA(5);`RA(6);`RA(7);`RA(8);`RA(9);`RA(10);`RA(11);`RA(12);`RA(13);`RA(14);
    `RB(0);`RB(1);`RB(2);`RB(3);`RB(4);`RB(5);`RB(6);`RB(7);`RB(8);`RB(9);`RB(10);`RB(11);`RB(12);`RB(13);`RB(14);
    $display("SEED released; running vs golden");
  end

  // ---- monitor: first ROM reads (debug the harness before trusting the diff) ----
  int dbgn = 0;
  always @(posedge clk) if (!rst && mst==M_ACK && !lwe && la >= 32'hFF800000 && dbgn < 18) begin
    $display("ROMrd[%0d] addr=%08h  seeded=%b  g_pc[%0d]=%08h", dbgn, la, seeded, gi, g_pc[gi]);
    dbgn <= dbgn + 1;
  end

  // ---- per-CYCLE flag trace through the MOVE(FFA6B3A0) + CMPI(FFA6B3C0): does st_q update, just
  //      LATER than my opcode-fetch sampling? (agent proved the RTL flag logic correct in isolation) ----
  always @(posedge clk) if (!rst && seeded && pc_w>=32'hFFA6B300 && pc_w<=32'hFFA6B3F0) begin
    $display("FLGT pc=%08h state=%0d st=%08h  (M_ACK=%b la=%08h isop=%b)",
             pc_w, state_w, u_core.u_status_reg.st_q, (mst==M_ACK), la, l_isop);
  end

  // ---- cycle trace: see exactly what the core does after reset ----
  int cyc = 0;
  always @(posedge clk) if (!rst && cyc < 60) begin
    $display("cyc%0d st=%0d req=%b we=%b addr=%08h sz=%0d ack=%b rdata=%08h pc=%08h",
             cyc, state_w, mem_req, mem_we, mem_addr, mem_size, mem_ack, mem_rdata, pc_w);
    cyc <= cyc + 1;
  end

  // ---- ring buffer of ALL mem accesses (for divergence forensics) ----
  localparam int RBN = 128;
  logic [31:0] rb_a [0:RBN-1];
  logic [31:0] rb_d [0:RBN-1];
  logic        rb_w [0:RBN-1];
  int rb_h = 0;
  always @(posedge clk) if (!rst && mem_ack) begin      // mem_ack high = value valid, la still latched
    rb_a[rb_h % RBN] <= la;
    rb_d[rb_h % RBN] <= lwe ? lwd : mem_rdata;
    rb_w[rb_h % RBN] <= lwe;
    rb_h <= rb_h + 1;
  end
  function automatic string rgn(input [31:0] a);
    if (a >= 32'hFF800000)                          rgn = "ROM";
    else if (a >= 32'h01000000 && a < 32'h01100000) rgn = "RAM";
    else if (a >= 32'h01A00000 && a < 32'h01A80100) rgn = "DMA";
    else                                            rgn = "IO ";
  endfunction

  // ---- FULL-STATE diff: compare PC + ST(flags) + A0-14/B0-14/SP every ROM read; pin the exact
  //      field that first diverges (a flag/reg bug is caught AT its instruction, not reads later) ----
  int gi = 0, matched = 0;
  bit diverged = 0, done = 0;
  // Drive the DMA-done (X1) interrupt from the golden: whenever the next expected golden PC is the
  // X1 vector, MAME took the interrupt there -> make the RTL take it too. Deasserts as soon as gi
  // advances past the vector (RTL fetched 0xFFFFFFC0 and matched). Handles all ~19 blit-done IRQs.
  assign lint1_drv = seeded && !done && (gi < ngold) && (g_pc[gi] == 32'hFFFFFFC0);
  // interrupt-entry forensics (DMA-done X1): trace the RTL cycle-by-cycle around the entry
  int itr = 0;
  always @(posedge clk) if (!rst && seeded && gi >= 1533 && itr < 90) begin
    $display("IENT gi=%0d pc=%08h state=%0d ST=%08h SP=%08h ipend=%04h ienb=%04h itake=%b lint1=%b maddr=%08h req=%b we=%b ack=%b",
      gi, pc_w, state_w, u_core.u_status_reg.st_q, u_core.u_regfile.sp_q,
      u_core.io_intpend, u_core.io_intenb, u_core.int_take, lint1_drv, mem_addr, mem_req, mem_we, mem_ack);
    itr <= itr + 1;
  end
  integer rbad;
  logic [31:0] op_pc_q = 32'hFFFFFFFF;   // PC of the PREVIOUS opcode fetch = the CULPRIT of a state diff
  task automatic showdiv(input string fld, input [31:0] mv, input [31:0] rv);
    $display("############################################################");
    $display("DIVERGE read#%0d  field=%s  MAME=%08h  RTL=%08h", gi, fld, mv, rv);
    $display("   detected at fetch @%08h ; CULPRIT = the instruction fetched @%08h", la, op_pc_q);
    $display("   (%0d reads matched)", matched);
    // full-field dump: EVERY field that differs (so I know if it's flag-only vs a result bug)
    if (u_core.u_status_reg.st_q !== g_st[gi]) $display("     ST  MAME=%08h RTL=%08h <DIFF", g_st[gi], u_core.u_status_reg.st_q);
    if (u_core.u_regfile.sp_q     !== g_sp[gi]) $display("     SP  MAME=%08h RTL=%08h <DIFF", g_sp[gi], u_core.u_regfile.sp_q);
    for (int k=0;k<15;k++) if (u_core.u_regfile.a_regs[k] !== g_a[k][gi]) $display("     A%0d MAME=%08h RTL=%08h <DIFF", k, g_a[k][gi], u_core.u_regfile.a_regs[k]);
    for (int k=0;k<15;k++) if (u_core.u_regfile.b_regs[k] !== g_b[k][gi]) $display("     B%0d MAME=%08h RTL=%08h <DIFF", k, g_b[k][gi], u_core.u_regfile.b_regs[k]);
    $display("############################################################");
  endtask
  // SUBSEQUENCE alignment: MAME's golden read stream is a SUBSEQUENCE of the RTL's mem-access
  // stream (MAME's tap skips some multi-word operand fetches — '34010 icache/prefetch). So: advance
  // the golden pointer only when an RTL read MATCHES g_pc[gi]; RTL reads that don't match are extra
  // operand words MAME didn't log -> skip them. A REAL PC divergence = many RTL reads with no match.
  // RESYNC-ON-DIVERGENCE census: on any divergence, log+classify it, force the RTL to MAME's golden
  // state, and CONTINUE. One run censuses ALL divergences. Classify: io_touched (culprit read a
  // 0xC0000000 34010 I/O reg -> un-modeled video/io state, NOT a cpu bug) vs a REAL cpu bug.
  int miss = 0;
  int n_div = 0, n_io = 0, n_real = 0;
  logic [31:0] real_pc [0:63];
  logic        rsync_go = 0;
  int          rs_gi = 0, rs_cnt = 0;
  bit          bad;
  always @(posedge clk) if (!rst && seeded && !done) begin
    if (mst==M_ACK && !lwe && la >= 32'hFF800000 && gi < ngold) begin
      if (la === g_pc[gi]) begin
        miss <= 0;
        if (l_isop) begin
          op_pc_q <= la;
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
          matched <= matched + 1; gi <= gi + 1; if (gi+1 >= ngold) done <= 1;   // io_touched: mem FSM drives it
        end else begin
          matched <= matched + 1; gi <= gi + 1; if (gi+1 >= ngold) done <= 1;
        end
      end else begin
        miss <= miss + 1;
        // 16 (was 8): a driven X1 interrupt entry needs a few extra reads to realign on 0xFFFFFFC0;
        // a REAL control-flow split produces unbounded misses so this does not weaken the detector.
        if (miss >= 16) begin                    // PC split that never realigned = a real control-flow bug; stop
          showdiv("PC(no-align)", g_pc[gi], la);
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
    $display("CENSUS over %0d/%0d golden instructions (attract, resync-on-divergence):", matched, ngold);
    $display("  total divergences    = %0d", n_div);
    $display("  IO-GAP (34010 io/video reg reads — harness, NOT cpu bugs) = %0d", n_io);
    $display("  REAL cpu divergences = %0d", n_real);
    if (n_real > 0) begin
      $display("  REAL-divergence culprit PCs (first %0d):", (n_real<64)?n_real:64);
      for (int k=0; k < ((n_real<64)?n_real:64); k++) $display("     @%08h", real_pc[k]);
    end
    $display("  portrait-trigger writes seen: %0d (bit6=%0d)", n_ptrig, n_ptrig6);
    if (n_real==0 && !diverged)
      $display("RESULT: CPU FAITHFUL to MAME across the whole window — remaining diffs are ALL io/video harness gaps.");
    else if (diverged)
      $display("RESULT: stopped at an unrealigned PC split @read#%0d (real control-flow bug).", gi);
    else
      $display("RESULT: %0d REAL cpu divergences remain (culprit PCs above) + %0d io-gaps.", n_real, n_io);
    $display("=====================================================================");
    $finish;
  end
  initial begin #30_000_000; $display("TIMEOUT matched=%0d n_div=%0d n_io=%0d n_real=%0d",matched,n_div,n_io,n_real); $finish; end
endmodule
`default_nettype wire

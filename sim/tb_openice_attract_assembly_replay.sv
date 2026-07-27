// Open Ice deterministic attract-frame assembly/DMA/page oracle.
//
// Seeded at the real HHD.ASM DISPLAY dummy command (FF80AA90) immediately
// after MAME screen frame 1783.  The CPU continues through the real Open Ice
// assembly while the production Wolf DMA completion interrupt pumps all 125
// following descriptors at FF808260.  Commands and final writable video state
// are compared with the same MAME transaction.
`timescale 1ns/1ps
`default_nettype none

module tb_openice_attract_assembly_replay;
  import tms34010_pkg::*;
  import wolf_pkg::*;

  // MAME reports FF80AA90 from the command write tap: the two-word MMTM starts
  // at FF80AA70 and its register-list mask is at FF80AA80.  Resume at the
  // opcode so the captured dummy command itself is replayed.
  localparam logic [31:0] DISPLAY_CAPTURE_PC = 32'hFF80_AA90;
  localparam logic [31:0] DISPLAY_RESUME_PC  = 32'hFF80_AA70;
  localparam logic [31:0] DMA_GO_PC  = 32'hFF80_8260;
  localparam int TARGET_BLITS = 126;
  localparam int VRAM_WORDS = 32'h80000;
  localparam int PAL_WORDS = 32'h8000;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #5 clk = ~clk;

  logic [1:0] ce_div = 2'd0;
  always_ff @(posedge clk) begin
    if (rst) ce_div <= 2'd0;
    else     ce_div <= ce_div + 2'd1;
  end
  wire cpu_ce = (ce_div == 2'd0);

  logic cpu_req, cpu_we;
  logic [ADDR_WIDTH-1:0] cpu_addr;
  logic [FIELD_SIZE_WIDTH-1:0] cpu_size;
  logic [DATA_WIDTH-1:0] cpu_wdata, cpu_rdata;
  logic cpu_ack;
  core_state_t state_w;
  logic [ADDR_WIDTH-1:0] pc_w;
  instr_word_t instr_w;
  logic illegal_w;
  logic int1;

  tms34010_core u_core (
    .clk(clk), .ce_cpu(cpu_ce), .ce_pix(1'b0), .rst(rst),
    .mem_req(cpu_req), .mem_we(cpu_we), .mem_addr(cpu_addr),
    .mem_size(cpu_size), .mem_wdata(cpu_wdata),
    .mem_rdata(cpu_rdata), .mem_ack(cpu_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .lint1_in(int1)
  );

  logic mem_req, mem_we;
  logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata;
  logic mem_ack;
  yunit_mem_sameclock #(
    .AW(ADDR_WIDTH), .DW(DATA_WIDTH), .SW(FIELD_SIZE_WIDTH)
  ) u_membridge (
    .clk_cpu(clk), .ce_cpu(cpu_ce), .rst_cpu(rst),
    .c_req(cpu_req), .c_we(cpu_we), .c_addr(cpu_addr),
    .c_size(cpu_size), .c_wdata(cpu_wdata),
    .c_ack(cpu_ack), .c_rdata(cpu_rdata),
    .clk_sys(clk), .rst_sys(rst),
    .m_req(mem_req), .m_we(mem_we), .m_addr(mem_addr),
    .m_size(mem_size), .m_wdata(mem_wdata),
    .m_rdata(mem_rdata), .m_ack(mem_ack)
  );

  logic [7:0] gfx_mem [0:25'h17FFFFF];
  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  logic src_req_q, src_cool;
  logic [31:0] src_addr_q;
  logic [7:0] src_byte_q;
  integer fast_gfx = 0;
  initial begin
    if (!$value$plusargs("FAST_GFX=%d", fast_gfx)) fast_gfx = 0;
    if (!fast_gfx) begin
      $display("loading 24 MiB Open Ice graphics oracle...");
      $readmemh("../openice_gfx.hex", gfx_mem, 0, 25'h17FFFFF);
    end
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      src_ack <= 1'b0;
      src_data <= 8'd0;
      src_req_q <= 1'b0;
      src_cool <= 1'b0;
      src_addr_q <= 32'd0;
      src_byte_q <= 8'd0;
    end else begin
      src_ack <= 1'b0;
      src_cool <= src_ack;
      src_req_q <= src_req;
      if (src_req) begin
        src_addr_q <= src_addr;
        src_byte_q <= fast_gfx ? src_addr[7:0] : gfx_mem[src_addr[24:0]];
      end
      if (src_req && src_req_q && src_addr_q == src_addr &&
          !src_ack && !src_cool) begin
        src_data <= src_byte_q;
        src_ack <= 1'b1;
      end
    end
  end

  logic snd_data_wr, snd_data_rd, snd_reset;
  logic [7:0] snd_data_o;
  logic pic_wr, pic_reset, watchdog_kick;
  logic [7:0] pic_wdata;
  logic [1:0] gfxbank_o;
  logic erase_busy, blit_busy;
  logic [8:0] dma_q_highwater;
  logic dma_q_overflow;

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("../game_profiles/openice_maindata.hex"),
    .GFX_HEX("../../nbahangt_empty_gfx.hex"),
    .TIMED_IRQ_PUMP(1'b1), .PIC_STATUS_DELAY(1'b0)
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(8'hFF), .snd_stat(16'h1C00),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy),
    .dbg_dma_q_highwater(dma_q_highwater),
    .dbg_dma_q_overflow(dma_q_overflow)
  );

  logic [31:0] a_seed [0:14];
  logic [31:0] b_seed [0:14];
  logic [31:0] sp_seed, st_seed, pc_seed;
  logic [15:0] dma_seed [0:17];
  logic [15:0] io_seed [0:31];
  logic [15:0] control_seed;
  logic [15:0] expected [0:TARGET_BLITS-1][0:17];
  logic [31:0] expected_pc [0:TARGET_BLITS-1];
  logic [15:0] expected_vram [0:VRAM_WORDS-1];
  logic [15:0] expected_pal [0:PAL_WORDS-1];

  initial begin : load_oracles
    integer fh, n, raw;
    integer rank, frame_no, seq_no;
    reg [8*16-1:0] tag;
    reg [31:0] value, epc;
    reg [15:0] v0,v1,v2,v3,v4,v5,v6,v7,v8,v9;
    reg [15:0] v10,v11,v12,v13,v14,v15,v16,v17;

    for (int i = 0; i < 15; i++) begin
      a_seed[i] = '0;
      b_seed[i] = '0;
    end
    for (int i = 0; i < 18; i++) dma_seed[i] = '0;
    for (int i = 0; i < 32; i++) io_seed[i] = '0;

    fh = $fopen("../openice_attract_seed/openice_attract_seed_regs.txt", "r");
    if (fh == 0) begin $display("FAIL no Open Ice register seed"); $fatal(1); end
    n = 0;
    while (!$feof(fh)) begin
      if ($fscanf(fh, " %s %h", tag, value) == 2) begin
        if      (n == 0) pc_seed = value;
        else if (n == 1) st_seed = value;
        else if (n == 2) sp_seed = value;
        else if (n >= 3  && n <= 17) a_seed[n-3]  = value;
        else if (n >= 18 && n <= 32) b_seed[n-18] = value;
        n++;
      end
    end
    $fclose(fh);
    if (n != 33 || pc_seed != DISPLAY_RESUME_PC) begin
      $display("FAIL malformed Open Ice register seed n=%0d pc=%08h", n, pc_seed);
      $fatal(1);
    end

    fh = $fopen("../openice_attract_seed/openice_attract_seed_dma.txt", "r");
    if (fh == 0) begin $display("FAIL no Open Ice DMA seed"); $fatal(1); end
    while (!$feof(fh)) begin
      if ($fscanf(fh, " RAW%d %h", raw, value) == 2 && raw >= 0 && raw < 16)
        dma_seed[raw] = value[15:0];
    end
    $fclose(fh);
    dma_seed[0] = 16'h0000;
    dma_seed[16] = 16'h0000;
    dma_seed[17] = 16'h01FF;

    fh = $fopen("../openice_attract_seed/openice_attract_seed_io.txt", "r");
    if (fh == 0) begin $display("FAIL no Open Ice IO seed"); $fatal(1); end
    if ($fscanf(fh, " CONTROL %h", value) != 1) begin
      $display("FAIL malformed CONTROL seed"); $fatal(1);
    end
    control_seed = value[15:0];
    for (int i = 0; i < 32; i++) begin
      if ($fscanf(fh, " IO%d %h", raw, value) != 2 || raw != i) begin
        $display("FAIL malformed IO seed at %0d", i); $fatal(1);
      end
      io_seed[i] = value[15:0];
    end
    $fclose(fh);

    fh = $fopen("../openice_attract_seed/openice_attract_gos.txt", "r");
    if (fh == 0) begin $display("FAIL no Open Ice command oracle"); $fatal(1); end
    n = 0;
    while (n < TARGET_BLITS && !$feof(fh)) begin
      if ($fscanf(fh,
          " BLIT %d %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h PC=%h\n",
          rank, frame_no, seq_no,
          v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17,
          epc) == 22) begin
        expected[n][0]=v0;   expected[n][1]=v1;
        expected[n][2]=v2;   expected[n][3]=v3;
        expected[n][4]=v4;   expected[n][5]=v5;
        expected[n][6]=v6;   expected[n][7]=v7;
        expected[n][8]=v8;   expected[n][9]=v9;
        expected[n][10]=v10; expected[n][11]=v11;
        expected[n][12]=v12; expected[n][13]=v13;
        expected[n][14]=v14; expected[n][15]=v15;
        expected[n][16]=v16; expected[n][17]=v17;
        expected_pc[n]=epc;
        if (rank != 301 || seq_no != n+1) begin
          $display("FAIL malformed command row n=%0d rank=%0d seq=%0d",
                   n, rank, seq_no);
          $fatal(1);
        end
        n++;
      end
    end
    $fclose(fh);
    if (n != TARGET_BLITS) begin
      $display("FAIL command oracle has %0d/%0d rows", n, TARGET_BLITS);
      $fatal(1);
    end

    $readmemh("../openice_attract_seed/openice_attract_final_vram.hex",
              expected_vram);
    $readmemh("../openice_attract_seed/openice_attract_final_pal.hex",
              expected_pal);

    #1;
    $readmemh("../openice_attract_seed/openice_attract_seed_ram.hex",
              u_sys.u_mem.ram);
    $readmemh("../openice_attract_seed/openice_attract_seed_vram.hex",
              u_sys.u_mem.vram);
    $readmemh("../openice_attract_seed/openice_attract_seed_pal.hex",
              u_sys.u_mem.pal);
    u_sys.u_mem.rom[19'h7FFFE] = DISPLAY_RESUME_PC[15:0];
    u_sys.u_mem.rom[19'h7FFFF] = DISPLAY_RESUME_PC[31:16];
    $display("loaded Open Ice frame-1783 seed PC=%08h ST=%08h SP=%08h control=%04h",
             pc_seed, st_seed, sp_seed, control_seed);
  end

  bit seeded = 1'b0;
  initial begin : inject_seed
    wait (!rst);
    wait (state_w == CORE_FETCH && pc_w == DISPLAY_RESUME_PC);
    seeded = 1'b1;
    // A procedural deposit is deliberate here.  Questa warns that force of a
    // memory select from a loaded-array RHS can collapse multiple register
    // seeds onto one value.  These registers retain the deposited state until
    // the production logic next writes them, exactly like a save-state load.
    u_core.u_status_reg.st_q = st_seed;
    u_core.u_regfile.sp_q = sp_seed;
    for (int i = 0; i < 15; i++) begin
      u_core.u_regfile.a_regs[i] = a_seed[i];
      u_core.u_regfile.b_regs[i] = b_seed[i];
    end
    for (int i = 0; i < 18; i++) u_sys.u_dma.regf[i] = dma_seed[i];
    for (int i = 0; i < 32; i++) u_core.u_io_regs.io_reg[i] = io_seed[i];
    // INTPEND.X1P is NOT a stored bit: on silicon (and in MAME) it is a live
    // mirror of the LINT1 pin, and the core models it as
    // io_reg[INTPEND] | (lint1_lvl << INT_X1_BIT). MAME's captured INTPEND read
    // already has the pin folded in, so seeding it verbatim latches a phantom
    // X1P that never tracks the pin again. The GO at FF80AA90 deasserts the DMA
    // IRQ, so the real X1P is LOW when FF80AAA0 enables INT1; the interrupt is
    // meant to arrive ~3380 clocks later, after the producer loop has filled the
    // descriptor queue. Seeding the stale bit fires INT1 immediately, so the
    // builder consumes the queue before it is written.
    u_core.u_io_regs.io_reg[IO_IDX_INTPEND][INT_X1_BIT] = 1'b0;
    u_sys.u_mem.control_word = control_seed;
    u_sys.u_mem.videobank = control_seed[11];
    u_sys.u_mem.gfxbank = control_seed[9:8];
    $display("SEED_CHECK B6=%08h B11=%08h B14=%08h DPYSTRT=%04h",
             u_core.u_regfile.b_regs[6], u_core.u_regfile.b_regs[11],
             u_core.u_regfile.b_regs[14],
             u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT]);
    $display("SEED_IRQ int1=%0b blit_irq=%0b cad_valid=%0b busy=%0b state=%0d",
             int1, u_sys.u_dma.blit_irq, u_sys.u_dma.cadence_valid_r,
             u_sys.u_dma.busy_r, u_sys.u_dma.state);
    $display("released seed: real Open Ice DISPLAY and DMA IRQ assembly now run");
  end

  function automatic logic [15:0] actual_reg(input integer r);
    if (r == DMA_COMMAND) actual_reg = u_sys.u_dma.reg_wdata;
    else                  actual_reg = u_sys.u_dma.regf[r];
  endfunction

  integer blit_count = 0;
  integer cmd_errors = 0;
  integer illegal_count = 0;
  integer irq_entries = 0;
  logic irq_fetch_q = 1'b0;
  longint unsigned sys_cycles = 0;
  longint unsigned last_trig_cycle = 0;

  // DIAGNOSTIC (no RTL effect): the first genuinely CPU-computed command is
  // blit #2 -- blit #1's registers are the seeded snapshot and therefore prove
  // nothing. Log every DMA register write and every instruction fetch across
  // the seed..blit#3 window so the RTL write sequence can be diffed against
  // MAME's over the identical span.
  always @(posedge clk) begin : dma_write_probe
    if (!rst && seeded && blit_count < 3) begin
      if (u_sys.u_dma.reg_we)
        $display("DMAW blit=%0d pc=%08h idx=%0d data=%04h",
                 blit_count, pc_w, u_sys.u_dma.regnum_w, u_sys.u_dma.reg_wdata);
      if (cpu_ce && cpu_req && cpu_ack && !cpu_we && state_w == CORE_FETCH)
        $display("PCTR blit=%0d pc=%08h", blit_count, pc_w);
      // Full CPU bus transactions across the window. addr is a BIT address on
      // the 34010, so addr[3:0]!=0 is an unaligned field access -- the case
      // where a multi-word merge has to be right.
      if (cpu_ce && cpu_req && cpu_ack && state_w != CORE_FETCH)
        $display("BUS blit=%0d pc=%08h %s addr=%08h algn=%0d size=%0d data=%08h",
                 blit_count, pc_w, cpu_we ? "WR" : "RD", cpu_addr,
                 cpu_addr[3:0], cpu_size,
                 cpu_we ? cpu_wdata : cpu_rdata);
    end
  end

  // Interrupt-line probe: int1 is wolf_dma.blit_irq verbatim (wolf_memsys:399).
  // Log every edge with the DMA engine's internal state so an IRQ that is
  // already asserted at the GO is distinguishable from one raised by the GO.
  // Operands feeding the cadence decision, sampled on the trigger edge. This
  // separates "cadence never armed" (cadence_immediate_w) from "cadence armed
  // then cancelled by final_done_w".
  always @(posedge clk) begin : cadence_probe
    if (!rst && seeded && blit_count < 3 && u_sys.u_dma.trig_w)
      $display("CAD blit=%0d pc=%08h w=%04h h=%04h sx=%04h sy=%04h nonzero=%0b start=%0b imm=%0b",
               blit_count, pc_w, u_sys.u_dma.r_width, u_sys.u_dma.r_height,
               u_sys.u_dma.r_scalex, u_sys.u_dma.r_scaley,
               u_sys.u_dma.cadence_nonzero_w, u_sys.u_dma.cadence_start_w,
               u_sys.u_dma.cadence_immediate_w);
  end

  logic cadv_q;
  always @(posedge clk) begin : cadv_probe
    if (!rst && blit_count < 3) begin
      cadv_q <= u_sys.u_dma.cadence_valid_r;
      if (u_sys.u_dma.cadence_valid_r !== cadv_q)
        $display("CADV blit=%0d pc=%08h cad_valid=%0b state=%0d busy=%0b",
                 blit_count, pc_w, u_sys.u_dma.cadence_valid_r,
                 u_sys.u_dma.state, u_sys.u_dma.busy_r);
    end
  end

  // Separate "spurious interrupt" from "mis-executed TRAP instruction": both
  // land on 0xFFFFFFC0 (INT1 vector == TRAP 1 vector).
  always @(posedge clk) begin : int_take_probe
    if (!rst && seeded && blit_count < 3 && u_core.int_take)
      $display("INTTAKE pc=%08h int_req=%0b nmi=%0b vec=%08h intpend=%04h intenb=%04h ie=%0b",
               pc_w, u_core.int_req, u_core.nmi_req, u_core.int_vector,
               u_core.u_int_ctrl.intpend, u_core.u_int_ctrl.intenb,
               u_core.u_int_ctrl.ie);
  end

  logic int1_q, irq_q;
  always @(posedge clk) begin : irq_probe
    if (!rst && blit_count < 3) begin
      int1_q <= int1;
      irq_q  <= u_sys.u_dma.blit_irq;
      if ((int1 !== int1_q) || (u_sys.u_dma.blit_irq !== irq_q))
        $display("IRQ seeded=%0b blit=%0d pc=%08h int1=%0b blit_irq=%0b cad_valid=%0b busy=%0b state=%0d",
                 seeded, blit_count, pc_w, int1, u_sys.u_dma.blit_irq,
                 u_sys.u_dma.cadence_valid_r, u_sys.u_dma.busy_r,
                 u_sys.u_dma.state);
    end
  end

  // THE PAGE FLIP probe (TB-ONLY, no RTL effect).
  // MAME writes DPYADR at PC FF803A10 and DPYSTRT at FF803A40 once per frame,
  // alternating F02C <-> 000C (sim/build/openice_dpy_probe.txt).  Log every DUT
  // write to DPYCTL/DPYSTRT/DPYADR, every VSBLNK auto-reload, and the first
  // fetch of each PC in the FF8034xx..FF803Exx display-ISR region, so
  // "never written" is distinguishable from "written with the wrong value".
  integer dpy_writes = 0;
  integer dpy_isr_fetches = 0;
  integer vsb_reloads = 0;
  integer soak_reads = 0;
  always @(posedge clk) begin : dpy_probe
    if (!rst && seeded) begin
      if (u_core.u_io_regs.req && u_core.u_io_regs.we &&
          u_core.u_io_regs.is_io &&
          (u_core.u_io_regs.idx == IO_IDX_DPYCTL ||
           u_core.u_io_regs.idx == IO_IDX_DPYSTRT ||
           u_core.u_io_regs.idx == IO_IDX_DPYADR)) begin
        dpy_writes = dpy_writes + 1;
        $display("DPYW n=%0d idx=%02h wdata=%08h pc=%08h blit=%0d cyc=%0d",
                 dpy_writes, u_core.u_io_regs.idx, u_core.u_io_regs.wdata,
                 pc_w, blit_count, sys_cycles);
      end
      if (u_core.u_io_regs.vblank_start_o) begin
        vsb_reloads = vsb_reloads + 1;
        if (vsb_reloads <= 8)
          $display("VSBRELOAD n=%0d dpystrt=%04h cyc=%0d", vsb_reloads,
                   u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT], sys_cycles);
      end
      // What is the post-drain spin loop polling?
      if (blit_count >= TARGET_BLITS && soak_reads < 40 &&
          cpu_ce && cpu_req && cpu_ack && state_w != CORE_FETCH) begin
        soak_reads = soak_reads + 1;
        $display("SOAKBUS n=%0d pc=%08h %s addr=%08h size=%0d data=%08h",
                 soak_reads, pc_w, cpu_we ? "WR" : "RD", cpu_addr, cpu_size,
                 cpu_we ? cpu_wdata : cpu_rdata);
      end
      if (cpu_ce && cpu_req && cpu_ack && !cpu_we && state_w == CORE_FETCH &&
          pc_w >= 32'hFF80_3400 && pc_w < 32'hFF80_3F00) begin
        dpy_isr_fetches = dpy_isr_fetches + 1;
        if (dpy_isr_fetches <= 40)
          $display("DPYISR n=%0d pc=%08h blit=%0d cyc=%0d",
                   dpy_isr_fetches, pc_w, blit_count, sys_cycles);
      end
    end
  end

  // ---- DIAGNOSTIC WRITE-ATTRIBUTION SHADOW (observation only) -------------
  // Tags every framebuffer word with the in-flight command that last enqueued
  // a write to it.  Taps the PRODUCER side (fbq_push_w + fb_addr_w) so the tag
  // is unambiguously the command that generated the pixel, not whatever is
  // in flight when the write FIFO later drains.  exec_idx counts S_SETUP
  // entries (state==2) -- self-validating: it must end at TARGET_BLITS.
  // owner_class: 0 = never written, 1 = endskip_c==0 command, 2 = endskip_c!=0.
  byte    owner_class [0:VRAM_WORDS-1];
  integer owner_exec  [0:VRAM_WORDS-1];
  integer exec_idx = 0;
  integer prev_setup = 0;
  integer wr_es0 = 0, wr_esn = 0;
  initial begin
    for (int i = 0; i < VRAM_WORDS; i++) begin
      owner_class[i] = 8'd0;
      owner_exec[i]  = -1;
    end
  end
  always @(posedge clk) begin : write_attrib
    integer in_setup;
    in_setup = (int'(u_sys.u_dma.state) == 2) ? 1 : 0;
    if (!rst && seeded) begin
      if (in_setup && !prev_setup) exec_idx = exec_idx + 1;
      if (u_sys.u_dma.fbq_push_w) begin
        owner_exec[u_sys.u_dma.fb_addr_w]  = exec_idx;
        owner_class[u_sys.u_dma.fb_addr_w] =
            (u_sys.u_dma.endskip_c != 0) ? 8'd2 : 8'd1;
        if (u_sys.u_dma.endskip_c != 0) wr_esn = wr_esn + 1;
        else                            wr_es0 = wr_es0 + 1;
      end
    end
    prev_setup = in_setup;
  end

  always @(posedge clk) begin : monitor
    logic irq_fetch_now;
    sys_cycles <= sys_cycles + 1;
    irq_fetch_now = cpu_ce && cpu_req && cpu_ack && !cpu_we &&
                    state_w == CORE_FETCH && pc_w == DMA_GO_PC;
    irq_fetch_q <= irq_fetch_now;
    if (!rst && seeded && irq_fetch_now && !irq_fetch_q)
      irq_entries <= irq_entries + 1;

    if (!rst && seeded && illegal_w) begin
      illegal_count <= illegal_count + 1;
      if (illegal_count == 0)
        $display("FAIL illegal opcode pc=%08h instr=%04h state=%0d",
                 pc_w, instr_w, state_w);
    end

    if (!rst && seeded && u_sys.u_dma.trig_w) begin
      if (blit_count >= TARGET_BLITS) begin
        $display("FAIL extra DMA trigger #%0d pc=%08h", blit_count+1, pc_w);
        cmd_errors <= cmd_errors + 1;
      end else begin
        for (int r = 0; r < 18; r++) begin
          if (actual_reg(r) !== expected[blit_count][r]) begin
            if (cmd_errors < 16)
              $display("FAIL BLIT #%0d reg[%0d]=%04h expected=%04h pc=%08h",
                       blit_count+1, r, actual_reg(r), expected[blit_count][r],
                       pc_w);
            cmd_errors <= cmd_errors + 1;
          end
        end
        // DIAGNOSTIC (display only): log ALL 18 DMA regs for EVERY command so
        // destination rects are recoverable offline from the DUT side without
        // trusting the MAME gospel file.  No oracle term is touched.
        $display("OPENICE_ASM_BLIT #%0d delta_sys=%0d rtl_pc=%08h mame_pc=%08h R %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h",
                 blit_count+1, sys_cycles-last_trig_cycle, pc_w,
                 expected_pc[blit_count],
                 actual_reg(0),  actual_reg(1),  actual_reg(2),  actual_reg(3),
                 actual_reg(4),  actual_reg(5),  actual_reg(6),  actual_reg(7),
                 actual_reg(8),  actual_reg(9),  actual_reg(10), actual_reg(11),
                 actual_reg(12), actual_reg(13), actual_reg(14), actual_reg(15),
                 actual_reg(16), actual_reg(17));
      end
      last_trig_cycle <= sys_cycles;
      blit_count <= blit_count + 1;
    end
  end

  initial begin : run
    integer vram_errors, pal_errors, changed_checks;
    repeat (20) @(posedge clk);
    rst <= 1'b0;
    wait (seeded);
    wait (blit_count != 0);
    while (blit_count < TARGET_BLITS &&
           (sys_cycles - last_trig_cycle) < 500_000)
      @(posedge clk);
    if (blit_count < TARGET_BLITS)
      $display("FAIL OPENICE_ASSEMBLY_STALLED blits=%0d/%0d no_trigger_sys=%0d pc=%08h q_highwater=%0d q_overflow=%0b",
               blit_count, TARGET_BLITS, sys_cycles-last_trig_cycle, pc_w,
               dma_q_highwater, dma_q_overflow);
    wait (!blit_busy);
    repeat (32) @(posedge clk);

    vram_errors = 0;
    changed_checks = 0;
    if (!fast_gfx) begin
      for (int addr = 0; addr < VRAM_WORDS; addr++) begin
        changed_checks++;
        if (u_sys.u_mem.vram[addr] !== expected_vram[addr]) begin
          if (vram_errors < 16)
            $display("FAIL VRAM addr=%05h row=%0d x=%0d got=%04h expected=%04h",
                     addr, addr >> 9, addr & 511,
                     u_sys.u_mem.vram[addr], expected_vram[addr]);
          vram_errors++;
        end
      end
    end

    pal_errors = 0;
    for (int addr = 0; addr < PAL_WORDS; addr++) begin
      if (u_sys.u_mem.pal[addr] !== expected_pal[addr]) begin
        if (pal_errors < 8)
          $display("FAIL PAL addr=%04h got=%04h expected=%04h",
                   addr, u_sys.u_mem.pal[addr], expected_pal[addr]);
        pal_errors++;
      end
    end

    $display("OPENICE_DPY_PROBE dpy_writes=%0d dpy_isr_fetches=%0d vsb_reloads=%0d",
             dpy_writes, dpy_isr_fetches, vsb_reloads);
    $display("OPENICE_PAGE_ORACLE checks=%0d vram_errors=%0d pal_errors=%0d",
             changed_checks, vram_errors, pal_errors);
    $display("OPENICE_ASSEMBLY_ORACLE blits=%0d irq_entries=%0d command_errors=%0d illegal=%0d q_highwater=%0d q_overflow=%0b DPYSTRT=%04h DPYADR=%04h",
             blit_count, irq_entries, cmd_errors, illegal_count,
             dma_q_highwater, dma_q_overflow,
             u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT],
             u_core.u_io_regs.io_reg[IO_IDX_DPYADR]);
    if (blit_count == TARGET_BLITS && cmd_errors == 0 &&
        illegal_count == 0 && vram_errors == 0 && pal_errors == 0 &&
        u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT] == 16'h000C &&
        u_core.u_io_regs.io_reg[IO_IDX_DPYADR] == 16'h000C)
      $display("RESULT PASS: Open Ice frame-1783 assembly, DMA queue, page, palette, and flip match MAME");
    else
      $display("RESULT FAIL: Open Ice deterministic attract assembly/page mismatch");
    // DIAGNOSTIC DUMPS (after the verdict is printed, so the oracle is
    // unchanged): the DUT framebuffer plus the per-word write attribution.
    $writememh("openice_dut_vram.hex",   u_sys.u_mem.vram);
    $writememh("openice_owner_class.hex", owner_class);
    begin : dump_owner_exec
      integer ofh;
      ofh = $fopen("openice_owner_exec.hex", "w");
      for (int a = 0; a < VRAM_WORDS; a++) $fdisplay(ofh, "%0d", owner_exec[a]);
      $fclose(ofh);
    end
    $display("OPENICE_WRITE_ATTRIB exec_idx=%0d target=%0d pushes_endskip0=%0d pushes_endskipN=%0d",
             exec_idx, TARGET_BLITS, wr_es0, wr_esn);
    // DIAGNOSTIC SOAK (after the verdict is printed, so the oracle is unchanged):
    // the oracle samples the moment the DMA queue drains.  MAME's page flip at
    // FF803A10/FF803A40 happens in mainline code, so keep the CPU running and
    // report whether it EVER reaches that code.
    $display("SOAK_START pc=%08h dpy_writes=%0d", pc_w, dpy_writes);
    for (int s = 0; s < 40; s++) begin
      repeat (100_000) @(posedge clk);
      $display("SOAK s=%0d pc=%08h state=%0d int1=%0b blits=%0d dpy_writes=%0d",
               s, pc_w, state_w, int1, blit_count, dpy_writes);
    end
    $display("SOAK_END pc=%08h dpy_writes=%0d dpy_isr_fetches=%0d vsb_reloads=%0d DPYSTRT=%04h DPYADR=%04h",
             pc_w, dpy_writes, dpy_isr_fetches, vsb_reloads,
             u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT],
             u_core.u_io_regs.io_reg[IO_IDX_DPYADR]);
    $finish;
  end

  initial begin : watchdog
    #250_000_000;
    $display("RESULT FAIL: Open Ice attract replay timeout pc=%08h state=%0d blits=%0d busy=%0b int1=%0b",
             pc_w, state_w, blit_count, blit_busy, int1);
    $fatal(1);
  end
endmodule

`default_nettype wire

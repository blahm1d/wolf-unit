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
    u_sys.u_mem.control_word = control_seed;
    u_sys.u_mem.videobank = control_seed[11];
    u_sys.u_mem.gfxbank = control_seed[9:8];
    $display("SEED_CHECK B6=%08h B11=%08h B14=%08h DPYSTRT=%04h",
             u_core.u_regfile.b_regs[6], u_core.u_regfile.b_regs[11],
             u_core.u_regfile.b_regs[14],
             u_core.u_io_regs.io_reg[IO_IDX_DPYSTRT]);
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
        if (blit_count < 3 || ((blit_count+1) % 32) == 0 ||
            blit_count == TARGET_BLITS-1)
          $display("OPENICE_ASM_BLIT #%0d delta_sys=%0d cmd=%04h src=%04h%04h x=%04h y=%04h w=%04h h=%04h rtl_pc=%08h mame_pc=%08h",
                   blit_count+1, sys_cycles-last_trig_cycle,
                   actual_reg(1), actual_reg(3), actual_reg(2),
                   actual_reg(4), actual_reg(5), actual_reg(6), actual_reg(7), pc_w,
                   expected_pc[blit_count]);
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

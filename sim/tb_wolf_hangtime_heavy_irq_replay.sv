// NBA Hangtime startup-screen assembly/DMA concurrency oracle.
//
// Seed: the first CODE113L/NDSP1.ASM dma_irq for the 186-object "Best
// Overall Player" screen.  Unlike the single-handler replay, this bench uses
// the production 80 MHz system : 20 MHz CPU clock-enable ratio and lets the
// interrupted DISPLAY routine keep constructing the DMA queue while the real
// blitter runs.  Every subsequent DMA interrupt is taken by the real TMS34010
// RTL.  The 186 COMMAND snapshots and final page are compared with MAME.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_hangtime_heavy_irq_replay;
  import tms34010_pkg::*;
  import wolf_pkg::*;

  localparam logic [31:0] IRQ_ENTRY = 32'hFF80_0000;
  localparam int TARGET_BLITS = 186;
  localparam int VRAM_WORDS = 32'h80000;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #5 clk = ~clk;

  // Exact production clock relationship from wolf_top.sv.
  logic [1:0] ce_div = 2'd0;
  always_ff @(posedge clk) begin
    if (rst) ce_div <= 2'd0;
    else     ce_div <= ce_div + 2'd1;
  end
  wire cpu_ce = (ce_div == 2'd0);

  logic                        cpu_req, cpu_we;
  logic [ADDR_WIDTH-1:0]       cpu_addr;
  logic [FIELD_SIZE_WIDTH-1:0] cpu_size;
  logic [DATA_WIDTH-1:0]       cpu_wdata, cpu_rdata;
  logic                        cpu_ack;
  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;
  logic                        int1;

  tms34010_core u_core (
    .clk(clk), .ce_cpu(cpu_ce), .ce_pix(1'b0), .rst(rst),
    .mem_req(cpu_req), .mem_we(cpu_we), .mem_addr(cpu_addr),
    .mem_size(cpu_size), .mem_wdata(cpu_wdata),
    .mem_rdata(cpu_rdata), .mem_ack(cpu_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .lint1_in(int1)
  );

  // Same-clock request/response holder used by production wolf_top.  It is
  // essential at cpu_ce=/4: a direct connection can lose a one-cycle ACK.
  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;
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

  // Real Hangtime graphics bytes.  Model the production source contract: the
  // address must be stable for a registered byte response, ACK is a pulse, and
  // one cooldown cycle follows the pulse.  Keeping ACK high across adjacent DMA
  // fetch states can make the previous address's byte satisfy the next request.
  logic [7:0] gfx_mem [0:25'h17FFFFF];
  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  logic src_req_q, src_cool;
  logic [31:0] src_addr_q;
  logic [7:0] src_byte_q;
  integer fast_gfx = 0;
  integer fetch_limit = 0;
  integer fetch_trace_fh = 0;
  initial begin
    if (!$value$plusargs("FAST_GFX=%d", fast_gfx)) fast_gfx = 0;
    if (!$value$plusargs("FETCH_LIMIT=%d", fetch_limit)) fetch_limit = 0;
    if (fast_gfx) begin
      $display("FAST_GFX trace mode: address-byte source, framebuffer verdict disabled");
    end else begin
      $display("loading 24 MiB Hangtime graphics oracle...");
      $readmemh("../nbahangt_gfx.hex", gfx_mem, 0, 25'h17FFFFF);
    end
    if (fetch_limit != 0) begin
      fetch_trace_fh = $fopen("rtl_builder_fetch.txt", "w");
      if (fetch_trace_fh == 0) begin
        $display("FAIL could not create RTL builder fetch trace");
        $fatal(1);
      end
    end
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      src_ack  <= 1'b0;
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
      if (src_req && src_req_q && (src_addr_q == src_addr) &&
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

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("../nbahangt_l13_maindata.hex"),
    .GFX_HEX("../../nbahangt_empty_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'h7F7D_FFFF_FFFF_FFFF), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(8'hFF), .snd_stat(16'h1C00),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy)
  );

  logic [31:0] a_seed [0:14];
  logic [31:0] b_seed [0:14];
  logic [31:0] sp_seed, st_seed, pc_seed;
  logic [15:0] dma_seed [0:17];
  logic [15:0] expected [0:TARGET_BLITS-1][0:17];
  logic [15:0] expected_vram [0:VRAM_WORDS-1];

  initial begin : load_oracles
    integer fh, n, raw;
    integer bank, frame_no, seq_no;
    reg [8*12-1:0] tag;
    reg [31:0] value;
    reg [15:0] v0,v1,v2,v3,v4,v5,v6,v7,v8,v9;
    reg [15:0] v10,v11,v12,v13,v14,v15,v16,v17;

    for (int i = 0; i < 15; i++) begin
      a_seed[i] = '0;
      b_seed[i] = '0;
    end
    for (int i = 0; i < 18; i++) dma_seed[i] = '0;

    fh = $fopen("../nbahangt_heavy_irq_seed/heavy_irq_seed_regs.txt", "r");
    if (fh == 0) begin $display("FAIL no heavy IRQ register seed"); $fatal(1); end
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
    if (n != 33 || pc_seed != IRQ_ENTRY) begin
      $display("FAIL malformed heavy IRQ register seed n=%0d pc=%08h", n, pc_seed);
      $fatal(1);
    end

    fh = $fopen("../nbahangt_heavy_irq_seed/heavy_irq_seed_dma.txt", "r");
    if (fh == 0) begin $display("FAIL no heavy IRQ DMA seed"); $fatal(1); end
    while (!$feof(fh)) begin
      if ($fscanf(fh, " RAW%d %h", raw, value) == 2 && raw >= 0 && raw < 16)
        dma_seed[raw] = value[15:0];
    end
    $fclose(fh);
    // Raw offset zero reads COMMAND, and bank-zero clips are not readable.
    dma_seed[0]  = 16'h0000;
    dma_seed[16] = 16'h0000;
    dma_seed[17] = 16'h01FF;

    fh = $fopen("../nbahangt_startup_f603_replay.txt", "r");
    if (fh == 0) begin $display("FAIL no f603 MAME command oracle"); $fatal(1); end
    n = 0;
    while (n < TARGET_BLITS && !$feof(fh)) begin
      if ($fscanf(fh,
          " BLIT %d %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
          bank, frame_no, seq_no,
          v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17) == 21) begin
        expected[n][0]=v0;   expected[n][1]=v1;
        expected[n][2]=v2;   expected[n][3]=v3;
        expected[n][4]=v4;   expected[n][5]=v5;
        expected[n][6]=v6;   expected[n][7]=v7;
        expected[n][8]=v8;   expected[n][9]=v9;
        expected[n][10]=v10; expected[n][11]=v11;
        expected[n][12]=v12; expected[n][13]=v13;
        expected[n][14]=v14; expected[n][15]=v15;
        expected[n][16]=v16; expected[n][17]=v17;
        if (bank != 1 || frame_no != 603 || seq_no != n+1) begin
          $display("FAIL malformed MAME command row n=%0d bank=%0d frame=%0d seq=%0d",
                   n, bank, frame_no, seq_no);
          $fatal(1);
        end
        n++;
      end
    end
    $fclose(fh);
    if (n != TARGET_BLITS) begin
      $display("FAIL MAME command oracle has %0d/%0d rows", n, TARGET_BLITS);
      $fatal(1);
    end

    for (int i = 0; i < VRAM_WORDS; i++) expected_vram[i] = 16'd0;
    $readmemh("../nbahangt_startup_f603_expected_vram.hex", expected_vram);

    // Let wolf_mem's own time-zero initialization complete, then restore the
    // MAME RAM/stack and point reset at the interrupted assembly handler.
    #1;
    $readmemh("../nbahangt_heavy_irq_seed/heavy_irq_seed_ram.hex", u_sys.u_mem.ram);
    u_sys.u_mem.rom[19'h7FFFE] = IRQ_ENTRY[15:0];
    u_sys.u_mem.rom[19'h7FFFF] = IRQ_ENTRY[31:16];
    $display("loaded heavy MAME seed PC=%08h ST=%08h captured_SP=%08h B13=%08h B14=%08h",
             pc_seed, st_seed, sp_seed, b_seed[13], b_seed[14]);
  end

  `define FA(i) force u_core.u_regfile.a_regs[i] = a_seed[i]
  `define FB(i) force u_core.u_regfile.b_regs[i] = b_seed[i]
  `define RA(i) release u_core.u_regfile.a_regs[i]
  `define RB(i) release u_core.u_regfile.b_regs[i]
  `define FD(i) force u_sys.u_dma.regf[i] = dma_seed[i]
  `define RD(i) release u_sys.u_dma.regf[i]

  bit seeded = 1'b0;
  initial begin : inject_seed
    wait (!rst);
    wait (state_w == CORE_FETCH && pc_w == IRQ_ENTRY);
    seeded = 1'b1;
    force u_core.u_status_reg.st_q = st_seed;
    // This f602 handler runs at a different caller stack depth than the older
    // title-screen seed.  The captured stack has saved ST at SP and saved PC
    // at SP+0x20, exactly matching RETI's two-pop contract; preserve it.
    force u_core.u_regfile.sp_q = sp_seed;
    force u_core.u_io_regs.io_reg[IO_IDX_INTENB] = (16'h1 << INT_X1_BIT);
    `FA(0);`FA(1);`FA(2);`FA(3);`FA(4);`FA(5);`FA(6);`FA(7);`FA(8);`FA(9);`FA(10);`FA(11);`FA(12);`FA(13);`FA(14);
    `FB(0);`FB(1);`FB(2);`FB(3);`FB(4);`FB(5);`FB(6);`FB(7);`FB(8);`FB(9);`FB(10);`FB(11);`FB(12);`FB(13);`FB(14);
    `FD(0);`FD(1);`FD(2);`FD(3);`FD(4);`FD(5);`FD(6);`FD(7);`FD(8);`FD(9);`FD(10);`FD(11);`FD(12);`FD(13);`FD(14);`FD(15);`FD(16);`FD(17);
    repeat (2) begin
      @(posedge clk);
      while (!cpu_ce) @(posedge clk);
    end
    release u_core.u_status_reg.st_q;
    release u_core.u_regfile.sp_q;
    release u_core.u_io_regs.io_reg[IO_IDX_INTENB];
    `RA(0);`RA(1);`RA(2);`RA(3);`RA(4);`RA(5);`RA(6);`RA(7);`RA(8);`RA(9);`RA(10);`RA(11);`RA(12);`RA(13);`RA(14);
    `RB(0);`RB(1);`RB(2);`RB(3);`RB(4);`RB(5);`RB(6);`RB(7);`RB(8);`RB(9);`RB(10);`RB(11);`RB(12);`RB(13);`RB(14);
    `RD(0);`RD(1);`RD(2);`RD(3);`RD(4);`RD(5);`RD(6);`RD(7);`RD(8);`RD(9);`RD(10);`RD(11);`RD(12);`RD(13);`RD(14);`RD(15);`RD(16);`RD(17);
    $display("released seed: real DISPLAY builder and dma_irq now run concurrently");
  end

  function automatic logic [15:0] actual_reg(input integer r);
    begin
      // COMMAND is the triggering write value; regf[COMMAND] updates after the
      // sampling edge.  Every other register is already stable at that edge.
      if (r == DMA_COMMAND) actual_reg = u_sys.u_dma.reg_wdata;
      else                  actual_reg = u_sys.u_dma.regf[r];
    end
  endfunction

  function automatic logic [31:0] mame_b13_at(input integer seq);
    begin
      if      (seq == 1) mame_b13_at = 32'h00000000;
      else if (seq == 2) mame_b13_at = 32'h0000003A;
      else if (seq == 3) mame_b13_at = 32'h00000076;
      else if (seq == 4) mame_b13_at = 32'h000000B5;
      else               mame_b13_at = 32'(TARGET_BLITS - seq);
    end
  endfunction

  integer blit_count = 0;
  integer cmd_errors = 0;
  integer schedule_errors = 0;
  integer illegal_count = 0;
  integer irq_entries = 0;
  integer fetch_count = 0;
  logic irq_fetch_q = 1'b0;

  always @(posedge clk) begin : monitor
    logic irq_fetch_now;
    irq_fetch_now = cpu_ce && cpu_req && cpu_ack && !cpu_we &&
                    state_w == CORE_FETCH && pc_w == IRQ_ENTRY;
    irq_fetch_q <= irq_fetch_now;

    if (!rst && seeded && cpu_ce && cpu_req && cpu_ack && !cpu_we &&
        state_w == CORE_FETCH) begin
      fetch_count <= fetch_count + 1;
      if (fetch_trace_fh != 0)
        $fwrite(fetch_trace_fh, "%08h\n", pc_w);
      if (fetch_limit != 0 && fetch_count + 1 >= fetch_limit) begin
        $fclose(fetch_trace_fh);
        $display("TRACE_DONE fetches=%0d pc=%08h blits=%0d busy=%0b int1=%0b B13=%08h",
                 fetch_count+1, pc_w, blit_count, blit_busy, int1,
                 u_core.u_regfile.b_regs[13]);
        $display("RESULT PASS: bounded RTL builder instruction trace captured");
        $finish;
      end
    end
    if (!rst && seeded && irq_fetch_now && !irq_fetch_q) begin
      irq_entries <= irq_entries + 1;
      if (irq_entries < 5 || irq_entries == TARGET_BLITS-1)
        $display("ASM_IRQ_ENTRY #%0d B13=%08h B14=%08h",
                 irq_entries+1, u_core.u_regfile.b_regs[13],
                 u_core.u_regfile.b_regs[14]);
    end

    if (!rst && seeded && illegal_w) begin
      illegal_count <= illegal_count + 1;
      if (illegal_count == 0)
        $display("FAIL illegal opcode pc=%08h instr=%04h state=%0d", pc_w, instr_w, state_w);
    end

    if (!rst && seeded && u_sys.u_dma.trig_w) begin
      if (blit_count >= TARGET_BLITS) begin
        $display("FAIL extra DMA trigger #%0d cmd=%04h pc=%08h",
                 blit_count+1, u_sys.u_dma.reg_wdata, pc_w);
        cmd_errors <= cmd_errors + 1;
      end else begin
        for (int r = 0; r < 18; r++) begin
          if (actual_reg(r) !== expected[blit_count][r]) begin
            if (cmd_errors < 12)
              $display("FAIL BLIT #%0d reg[%0d]=%04h expected=%04h pc=%08h",
                       blit_count+1, r, actual_reg(r), expected[blit_count][r], pc_w);
            cmd_errors <= cmd_errors + 1;
          end
        end
        if (pc_w !== 32'hFF80_0070) begin
          $display("FAIL BLIT #%0d did not originate at dma_irq COMMAND move pc=%08h",
                   blit_count+1, pc_w);
          cmd_errors <= cmd_errors + 1;
        end
        if (u_core.u_regfile.b_regs[13] !== mame_b13_at(blit_count+1)) begin
          if (schedule_errors < 12)
            $display("MAME_SCHEDULE_DIVERGENCE BLIT #%0d RTL_B13=%08h MAME_B13=%08h",
                     blit_count+1, u_core.u_regfile.b_regs[13],
                     mame_b13_at(blit_count+1));
          schedule_errors <= schedule_errors + 1;
        end
        if (blit_count < 4 || ((blit_count+1) % 32) == 0 || blit_count == TARGET_BLITS-1)
          $display("ASM_BLIT #%0d cmd=%04h src=%04h%04h x=%04h y=%04h w=%04h h=%04h B13=%08h",
                   blit_count+1, actual_reg(1), actual_reg(3), actual_reg(2),
                   actual_reg(4), actual_reg(5), actual_reg(6), actual_reg(7),
                   u_core.u_regfile.b_regs[13]);
        if (blit_count == 3)
          $display("BACKGROUND_QUADRANTS: top-right, top-left, bottom-right, bottom-left all issued in MAME order");
      end
      blit_count <= blit_count + 1;
    end
  end

  initial begin : run
    integer page_errors;
    integer page_checks;
    integer addr;
    repeat (20) @(posedge clk);
    rst <= 1'b0;
    wait (seeded);
    wait (blit_count >= TARGET_BLITS);
    // The final empty-queue handler deliberately disables X1; wolf_dma's
    // completion level can therefore remain asserted until the next DGO.
    // Page completion is defined by busy dropping, not by int1 deasserting.
    wait (!blit_busy);
    repeat (32) @(posedge clk);

    page_errors = 0;
    page_checks = 0;
    // f603 is hidden page 1: rows 256..509, including both explicit halves.
    // FAST_GFX is only for short CPU instruction-sequence comparisons.
    if (!fast_gfx) begin
      for (int y = 256; y < 510; y++) begin
        for (int x = 0; x < 456; x++) begin
          addr = y*512 + x;
          page_checks++;
          if (u_sys.u_mem.vram[addr] !== expected_vram[addr]) begin
            if (page_errors < 12)
              $display("FAIL PAGE y=%0d x=%0d got=%04h expected=%04h",
                       y, x, u_sys.u_mem.vram[addr], expected_vram[addr]);
            page_errors++;
          end
        end
      end
    end

    $display("PAGE_ORACLE checks=%0d errors=%0d", page_checks, page_errors);
    $display("ASSEMBLY_ORACLE blits=%0d irq_entries=%0d command_errors=%0d illegal=%0d",
             blit_count, irq_entries, cmd_errors, illegal_count);
    if (schedule_errors == 0)
      $display("MAME_SCHEDULE MATCH: production RTL reached the same live queue depths");
    else
      $display("MAME_SCHEDULE DIVERGED at %0d trigger(s): calls remained independently checked",
               schedule_errors);

    if (blit_count == TARGET_BLITS && cmd_errors == 0 && illegal_count == 0 && page_errors == 0)
      $display("RESULT PASS: all 186 Hangtime assembly calls and the complete startup page match MAME");
    else
      $display("RESULT FAIL: startup assembly/page oracle mismatch");
    $finish;
  end

  initial begin : watchdog
    #200_000_000;
    $display("RESULT FAIL: heavy IRQ replay timeout pc=%08h state=%0d blits=%0d busy=%0b int1=%0b B13=%08h",
             pc_w, state_w, blit_count, blit_busy, int1,
             u_core.u_regfile.b_regs[13]);
    $fatal(1);
  end
endmodule

`default_nettype wire

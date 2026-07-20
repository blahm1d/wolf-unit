// Assembly-level NBA Hangtime DMA interrupt replay.
//
// Seed source: MAME nbahangt L1.3 at CODE113L/NDSP1.ASM dma_irq (FF800000).
// This bench runs the real TMS34010 RTL against the real wolf_memsys and the
// real Hangtime program ROM.  The queue, interrupt stack, and registers are
// copied from MAME; the six CPU long writes and the post-RETI state are checked
// against the assembly/MAME capture.  No synthetic bus master submits the DMA.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_hangtime_irq_replay;
  import tms34010_pkg::*;
  import wolf_pkg::*;

  localparam logic [31:0] IRQ_ENTRY  = 32'hFF80_0000;
  localparam logic [31:0] IRQ_RETURN = 32'hFF80_1CF0;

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
  logic                        int1;

  tms34010_core u_core (
    .clk(clk), .ce_cpu(1'b1), .ce_pix(1'b0), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .lint1_in(int1)
  );

  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= src_addr[7:0];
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

  initial begin : load_seed
    integer fh, n, idx, raw;
    reg [8*12-1:0] tag;
    reg [31:0] value;

    for (int i = 0; i < 15; i++) begin
      a_seed[i] = '0;
      b_seed[i] = '0;
    end
    for (int i = 0; i < 18; i++) dma_seed[i] = '0;

    fh = $fopen("../nbahangt_irq_seed/irq_seed_regs.txt", "r");
    if (fh == 0) begin $display("FAIL no Hangtime IRQ register seed"); $fatal(1); end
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
      $display("FAIL malformed Hangtime IRQ register seed n=%0d pc=%08h", n, pc_seed);
      $fatal(1);
    end

    fh = $fopen("../nbahangt_irq_seed/irq_seed_dma.txt", "r");
    if (fh == 0) begin $display("FAIL no Hangtime IRQ DMA seed"); $fatal(1); end
    while (!$feof(fh)) begin
      if ($fscanf(fh, " RAW%d %h", raw, value) == 2 && raw >= 0 && raw < 16)
        dma_seed[raw] = value[15:0];
    end
    $fclose(fh);
    // MAME dma_r aliases raw offset zero to COMMAND, and raw reads cannot
    // expose LEFT/RIGHTCLIP (logical 16/17).  DISPLAY initialized these to the
    // values recorded with the same first-GO capture.
    dma_seed[0]  = 16'h0000;
    dma_seed[16] = 16'h0000;
    dma_seed[17] = 16'h01FF;

    // Let wolf_mem's own time-zero initialization finish, then install the
    // MAME RAM snapshot and redirect the reset vector to the assembly seed.
    #1;
    $readmemh("../nbahangt_irq_seed/irq_seed_ram.hex", u_sys.u_mem.ram);
    u_sys.u_mem.rom[19'h7FFFE] = IRQ_ENTRY[15:0];
    u_sys.u_mem.rom[19'h7FFFF] = IRQ_ENTRY[31:16];
    $display("loaded MAME dma_irq seed PC=%08h ST=%08h SP=%08h B12=%08h B13=%08h B14=%08h",
             pc_seed, st_seed, sp_seed, b_seed[12], b_seed[13], b_seed[14]);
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
    force u_core.u_regfile.sp_q = sp_seed;
    force u_core.u_io_regs.io_reg[IO_IDX_INTENB] = (16'h1 << INT_X1_BIT);
    `FA(0);`FA(1);`FA(2);`FA(3);`FA(4);`FA(5);`FA(6);`FA(7);`FA(8);`FA(9);`FA(10);`FA(11);`FA(12);`FA(13);`FA(14);
    `FB(0);`FB(1);`FB(2);`FB(3);`FB(4);`FB(5);`FB(6);`FB(7);`FB(8);`FB(9);`FB(10);`FB(11);`FB(12);`FB(13);`FB(14);
    `FD(0);`FD(1);`FD(2);`FD(3);`FD(4);`FD(5);`FD(6);`FD(7);`FD(8);`FD(9);`FD(10);`FD(11);`FD(12);`FD(13);`FD(14);`FD(15);`FD(16);`FD(17);
    repeat (2) @(posedge clk);
    release u_core.u_status_reg.st_q;
    release u_core.u_regfile.sp_q;
    release u_core.u_io_regs.io_reg[IO_IDX_INTENB];
    `RA(0);`RA(1);`RA(2);`RA(3);`RA(4);`RA(5);`RA(6);`RA(7);`RA(8);`RA(9);`RA(10);`RA(11);`RA(12);`RA(13);`RA(14);
    `RB(0);`RB(1);`RB(2);`RB(3);`RB(4);`RB(5);`RB(6);`RB(7);`RB(8);`RB(9);`RB(10);`RB(11);`RB(12);`RB(13);`RB(14);
    `RD(0);`RD(1);`RD(2);`RD(3);`RD(4);`RD(5);`RD(6);`RD(7);`RD(8);`RD(9);`RD(10);`RD(11);`RD(12);`RD(13);`RD(14);`RD(15);`RD(16);`RD(17);
    $display("released MAME seed; executing CODE113L/NDSP1.ASM dma_irq");
  end

  localparam logic [31:0] EXP_ADDR [0:5] = '{
    32'h01A000A0, 32'h01A00080, 32'h01A00060,
    32'h01A00040, 32'h01A80020, 32'h01A80000
  };
  localparam logic [31:0] EXP_DATA [0:5] = '{
    32'h01000100, 32'h00000A0A, 32'h007B0064,
    32'h01000164, 32'h05D40857, 32'h80020000
  };

  logic ack_q = 1'b0;
  wire ack_now = mem_req && mem_ack;
  wire ack_edge = ack_now && !ack_q;
  int dma_writes = 0;
  int failures = 0;
  int state_failures = 0;
  int fetch_checks = 0;
  always @(posedge clk) begin
    if (rst) ack_q <= 1'b0;
    else ack_q <= ack_now;

    if (!rst && seeded && ack_edge && mem_we && mem_addr[31:20] == 12'h01A) begin
      if (dma_writes >= 6) begin
        $display("FAIL extra DMA write #%0d addr=%08h data=%08h pc=%08h",
                 dma_writes + 1, mem_addr, mem_wdata, pc_w);
        failures <= failures + 1;
      end else begin
        $display("ASM_DMA_WRITE #%0d pc=%08h addr=%08h data=%08h B12=%08h B13=%08h B14=%08h",
                 dma_writes + 1, pc_w, mem_addr, mem_wdata,
                 u_core.u_regfile.b_regs[12], u_core.u_regfile.b_regs[13],
                 u_core.u_regfile.b_regs[14]);
        if (mem_addr !== EXP_ADDR[dma_writes] || mem_wdata !== EXP_DATA[dma_writes]
            || mem_size !== FIELD_SIZE_WIDTH'(32)) begin
          $display("FAIL DMA write #%0d expected addr=%08h data=%08h size=32",
                   dma_writes + 1, EXP_ADDR[dma_writes], EXP_DATA[dma_writes]);
          failures <= failures + 1;
        end
      end
      dma_writes <= dma_writes + 1;
    end
  end

  // MAME architectural state at each ROM-fetch boundary through the handler.
  // The DMA-write log above samples at mem_ack, before this RTL's instruction
  // writeback edge, so B12/B14 there can legitimately appear one state behind
  // MAME's write-tap callback.  These fetch checks compare like with like.
  task automatic check_fetch_state(
      input logic [31:0] exp_st, exp_b12, exp_b13, exp_b14, exp_sp);
    begin
      fetch_checks++;
      $display("MAME_FETCH_STATE pc=%08h ST=%08h B12=%08h B13=%08h B14=%08h SP=%08h",
               pc_w, u_core.u_status_reg.st_q, u_core.u_regfile.b_regs[12],
               u_core.u_regfile.b_regs[13], u_core.u_regfile.b_regs[14],
               u_core.u_regfile.sp_q);
      if (u_core.u_status_reg.st_q !== exp_st
          || u_core.u_regfile.b_regs[12] !== exp_b12
          || u_core.u_regfile.b_regs[13] !== exp_b13
          || u_core.u_regfile.b_regs[14] !== exp_b14
          || u_core.u_regfile.sp_q !== exp_sp) begin
        $display("FAIL MAME fetch state pc=%08h ST=%08h/%08h B12=%08h/%08h B13=%08h/%08h B14=%08h/%08h SP=%08h/%08h",
                 pc_w, u_core.u_status_reg.st_q, exp_st,
                 u_core.u_regfile.b_regs[12], exp_b12,
                 u_core.u_regfile.b_regs[13], exp_b13,
                 u_core.u_regfile.b_regs[14], exp_b14,
                 u_core.u_regfile.sp_q, exp_sp);
        state_failures++;
      end
    end
  endtask

  always @(posedge clk) if (!rst && seeded && ack_edge && !mem_we
                            && state_w == CORE_FETCH) begin
    unique case (pc_w)
      32'hFF800000: check_fetch_state(32'h00000010,32'h01A000C0,32'h00000000,32'h0105D3E0,32'h01001C20);
      32'hFF800010: check_fetch_state(32'h00000010,32'h01A000A0,32'h00000000,32'h0105D3C0,32'h01001C20);
      32'hFF800020: check_fetch_state(32'h00000010,32'h01A00080,32'h00000000,32'h0105D3A0,32'h01001C20);
      32'hFF800030: check_fetch_state(32'h00000010,32'h01A00060,32'h00000000,32'h0105D380,32'h01001C20);
      32'hFF800040: check_fetch_state(32'h00000010,32'h01A00040,32'h00000000,32'h0105D360,32'h01001C20);
      32'hFF800050: check_fetch_state(32'h00000010,32'h01A80040,32'h00000000,32'h0105D360,32'h01001C20);
      32'hFF800060: check_fetch_state(32'h00000010,32'h01A80020,32'h00000000,32'h0105D340,32'h01001C20);
      32'hFF800070: check_fetch_state(32'h00000010,32'h01A80000,32'h00000000,32'h0105D320,32'h01001C20);
      32'hFF800080: check_fetch_state(32'h00000010,32'h01A000C0,32'h00000000,32'h0105D320,32'h01001C20);
      32'hFF800090: check_fetch_state(32'hC0000010,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF8000B0: check_fetch_state(32'hC0000010,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF8000C0: check_fetch_state(32'hC0000001,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF8000D0: check_fetch_state(32'hC0000001,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF8000E0: check_fetch_state(32'hC0000001,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF8000F0: check_fetch_state(32'hC0000001,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      32'hFF800100: check_fetch_state(32'hE0000001,32'h01A000C0,32'h00000000,32'h0105D320,32'h01001C20);
      32'hFF800110: check_fetch_state(32'hC0000001,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C20);
      IRQ_RETURN:     check_fetch_state(32'h60000030,32'h01A000C0,32'hFFFFFFFF,32'h0105D320,32'h01001C60);
      default: ;
    endcase
  end

  task automatic check32(input string name, input logic [31:0] got, expected);
    if (got !== expected) begin
      $display("FAIL %s got=%08h expected=%08h", name, got, expected);
      failures++;
    end else begin
      $display("ok %s=%08h", name, got);
    end
  endtask

  initial begin : run
    repeat (20) @(posedge clk);
    rst <= 1'b0;
    wait (seeded);
    wait (state_w == CORE_FETCH && pc_w == IRQ_RETURN && mem_req && mem_ack);
    // Sample after the return fetch is established, matching MAME's first
    // FF801CF0 state record immediately after RETI.
    #1;
    check32("dma_write_count", dma_writes, 32'd6);
    check32("B12 restored", u_core.u_regfile.b_regs[12], 32'h01A000C0);
    check32("B13 empty",    u_core.u_regfile.b_regs[13], 32'hFFFFFFFF);
    check32("B14 advanced", u_core.u_regfile.b_regs[14], 32'h0105D320);
    check32("SP after RETI", u_core.u_regfile.sp_q,       32'h01001C60);
    check32("ST after RETI", u_core.u_status_reg.st_q,    32'h60000030);
    check32("INTENB X1 disabled", {16'h0, u_core.u_io_regs.io_reg[IO_IDX_INTENB]}, 32'h00000000);
    check32("COMMAND", {16'h0, u_sys.u_dma.regf[DMA_COMMAND]}, 32'h00008002);
    check32("SAG", {u_sys.u_dma.regf[DMA_OFFSETHI], u_sys.u_dma.regf[DMA_OFFSETLO]}, 32'h05D40857);
    check32("XY", {u_sys.u_dma.regf[DMA_YSTART], u_sys.u_dma.regf[DMA_XSTART]}, 32'h01000164);
    check32("WH", {u_sys.u_dma.regf[DMA_HEIGHT], u_sys.u_dma.regf[DMA_WIDTH]}, 32'h007B0064);
    // MAME exposes FF8000D0/FF8000E0 as separate ROM reads while this core
    // coalesces those extension words into the FF8000C0 instruction fetch.
    // Their architectural state is identical to FF8000C0.  The ack-edge
    // monitor also cannot count the back-to-back RETI-target fetch, whose
    // complete state is checked explicitly above.  These 15 are therefore all
    // remaining equivalent RTL instruction boundaries, with RETI separate.
    check32("MAME fetch-state checks", fetch_checks, 32'd15);
    check32("MAME fetch-state mismatches", state_failures, 32'd0);
    if (!blit_busy) begin
      $display("FAIL COMMAND did not start the real DMA");
      failures++;
    end else $display("ok COMMAND started the real DMA");
    if (illegal_w) begin
      $display("FAIL illegal opcode during assembly handler");
      failures++;
    end

    if (failures == 0)
      $display("RESULT PASS: real Hangtime assembly dma_irq matched MAME calls/state/order through RETI");
    else
      $display("RESULT FAIL: %0d Hangtime assembly replay mismatch(es)", failures);
    $finish;
  end

  initial begin : watchdog
    #20_000_000;
    $display("RESULT FAIL: Hangtime assembly replay timeout pc=%08h state=%0d writes=%0d",
             pc_w, state_w, dma_writes);
    $fatal(1);
  end
endmodule

`default_nettype wire
